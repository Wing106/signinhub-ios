import SwiftUI
import WebKit
import UIKit

/// 把打包进来的 `backend/web`（安卓同款网页）用 WKWebView 加载起来。
///
/// 两个关键点：
/// 1. 用自定义 scheme `shb://local/` 提供静态资源，这样 `index.html` 里那些
///    以 `/` 开头的绝对路径（`/static/app.js`）才能正常解析到包内文件；
/// 2. 网页里的 `fetch('/api/...')` 被注入的脚本改写成走原生桥，
///    由 `LocalAPI` 用 Swift 应答——等价于安卓的 WebViewAssetLoader + LocalApi。
final class WebAssetHandler: NSObject, WKURLSchemeHandler {

    private let root: URL

    init(root: URL) {
        self.root = root
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        let file = root.appendingPathComponent(String(path.dropFirst()))

        if FileManager.default.fileExists(atPath: file.path) {
            let data = (try? Data(contentsOf: file)) ?? Data()
            let headers = [
                "Content-Type": WebAssetHandler.mime(file.pathExtension),
                "Content-Length": "\(data.count)",
                "Access-Control-Allow-Origin": "*",
                "Cache-Control": "no-cache",
            ]
            if let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) {
                task.didReceive(resp)
                task.didReceive(data)
                task.didFinish()
                return
            }
        }

        let body = Data("not found: \(path)".utf8)
        if let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1",
                                      headerFields: ["Content-Type": "text/plain; charset=utf-8"]) {
            task.didReceive(resp)
            task.didReceive(body)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "webmanifest": return "application/json; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "svg": return "image/svg+xml"
        case "ico": return "image/x-icon"
        case "woff", "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }
}

/// `fetch('/api/...')` → 原生 → `window.__shbReply(id, status, body)`
final class ApiBridge: NSObject, WKScriptMessageHandler {

    weak var webView: WKWebView?
    var onUIAction: ((String, String) -> Void)?

    func userContentController(_ userContentController: WKUserContentController,
                              didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }

        if let ui = body["ui"] as? String {
            let arg = body["arg"] as? String ?? ""
            DispatchQueue.main.async {
                self.onUIAction?(ui, arg)
            }
            return
        }

        let id = (body["id"] as? String ?? "").replacingOccurrences(of: "'", with: "")
        let path = body["path"] as? String ?? ""
        let method = (body["method"] as? String ?? "GET").uppercased()
        let payload = body["body"] as? String ?? ""

        Task { @MainActor in
            let (status, text) = await LocalAPI.handle(path: path, method: method, body: payload)
            let js = "window.__shbReply && window.__shbReply('\(id)', \(status), \(text));"
            self.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

final class WebShell: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {

    let webView: WKWebView
    @Published var failed = false
    @Published var ready = false
    @Published var uiAction: String?
    var pendingUIAction: ((String, String) -> Void)?
    private var started = false

    private let bridge = ApiBridge()
    private var assetHandler: WebAssetHandler?

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let content = WKUserContentController()
        content.addUserScript(WKUserScript(source: "window.__SHB_VERSION = '\(AppVersion.current)';\n" + WebShell.fetchShim,
                                           injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false))
        content.addUserScript(WKUserScript(source: WebShell.accountPanelScript,
                                           injectionTime: .atDocumentEnd,
                                           forMainFrameOnly: true))
        config.userContentController = content

        // 必须在创建 WKWebView 之前注册 scheme handler；
        // 注意这里用局部变量，super.init() 之前不能碰 self 的属性
        var registered: WebAssetHandler?
        if let root = Bundle.main.url(forResource: "web", withExtension: nil) {
            let handler = WebAssetHandler(root: root)
            config.setURLSchemeHandler(handler, forURLScheme: "shb")
            registered = handler
        } else {
            NSLog("[shb] 没找到打包的 web 资源")
        }

        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        self.assetHandler = registered

        content.add(bridge, name: "shb")
        bridge.webView = webView
        bridge.onUIAction = { [weak self] action, arg in
            guard let self = self else { return }
            if action == "run" {
                Task { @MainActor in await AppStore.shared.checkinAll() }
                return
            }
            self.uiAction = action + "|" + arg
        }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
    }

    func startOnce() {
        if started { return }
        started = true
        load()
    }

    /// 当前加载哪个页面：原版（index.html）或精简版（index-lite.html）
    private(set) var page = "index.html"

    func load(page name: String? = nil) {
        guard assetHandler != nil else {
            failed = true
            return
        }
        if let name = name { page = name }
        guard let url = URL(string: "shb://local/\(page)") else {
            failed = true
            return
        }
        failed = false
        webView.load(URLRequest(url: url))
    }

    func reload() {
        failed = false
        load()
    }

    /// 保存账号后强制刷新：reload() 之外再补一次 JS 侧的 location.reload()，
    /// 因为自定义 scheme 下有时 reload() 不重建 DOM，页面停在旧数据上。
    func reloadWeb() {
        // 直接重新发起一次导航（不是 reload()）：自定义 scheme 下 reload 会复用旧文档，
        // 页面里的 state 与 DOM 都不重建，表现就是「明明存了账号，界面还是旧的」。
        if let url = URL(string: "shb://local/\(page)") {
            webView.load(URLRequest(url: url))
        } else {
            webView.reload()
        }
    }

    /// 网页里的 alert()：不实现的话在 WKWebView 里是静默丢弃，
    /// 用户看不到任何提示（成长中心/诊断都吃过这个亏）。
    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let box = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        box.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        if let vc = webView.window?.rootViewController {
            vc.present(box, animated: true)
        } else {
            completionHandler()
        }
    }

    // 网页里的 target="_blank"（捐赠页、协议页等）改为当前 WebView 打开
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    // 非 http(s) 的 scheme 交给系统（微信、支付宝、App Store 等）
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        let allowed = ["http", "https", "about", "file", "data", "blob", "shb"]
        if allowed.contains(scheme) || scheme.isEmpty {
            decisionHandler(.allow)
            return
        }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        NSLog("[shb] 加载失败: \(error.localizedDescription)")
        failed = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        NSLog("[shb] 预加载失败: \(error.localizedDescription)")
        failed = true
    }


    /// 在「设置 → 使用说明」上方插入「账号管理」面板（复用现有 .panel 样式）
    private static let accountPanelScript = """
    (function () {
      if (window.__shbAcctPanel) { return; }
      window.__shbAcctPanel = true;
      var ARMED = {};

      function api(path, opts) { return fetch(path, opts || {}).then(function (r) { return r.json(); }); }
      function esc(t) {
        return String(t == null ? "" : t).replace(/[&<>"']/g, function (c) {
          return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
        });
      }

      function mount() {
        if (document.getElementById("acctPanel")) { render(); return; }
        var host = document.getElementById("guideList");
        if (!host) { setTimeout(mount, 700); return; }
        var sec = host.closest("section");
        if (!sec || !sec.parentNode) { setTimeout(mount, 700); return; }
        var panel = document.createElement("section");
        panel.className = "panel";
        panel.id = "acctPanel";
        panel.innerHTML =
          '<div class="panel-head"><h2>账号管理</h2><span class="muted small" id="acctState"></span></div>' +
          '<div id="acctList"></div>';
        sec.parentNode.insertBefore(panel, sec);
        render();
      }

      function render() {
        var box = document.getElementById("acctList");
        if (!box) { return; }
        api("/api/accounts").then(function (d) {
          var list = (d && d.list) || [];
          var st = document.getElementById("acctState");
          if (st) { st.textContent = list.length + " 个"; }
          if (!list.length) { box.innerHTML = '<p class="muted small">还没有账号，点右下角 ＋ 登录。</p>'; return; }

          box.innerHTML = list.map(function (a) {
            var done = a.status === "success" || a.status === "already";
            var fail = a.status === "fail";
            var color = fail ? "#ff6b6b" : (done ? "#37d67a" : "#8b97ab");
            var bal = (a.balance === null || a.balance === undefined) ? "—" : a.balance;
            var line = fail ? "失败" : (done ? "今日已签" : "未签到");
            return '<div class="row-btns" style="align-items:center;gap:10px;margin:12px 0">' +
              '<div style="flex:1;min-width:0">' +
                '<div style="font-size:14px">' + esc(a.name) +
                  ' <span class="muted small">' + esc(a.platform) + '</span></div>' +
                '<div class="muted small" style="color:' + color + '">' + line +
                  ' · 积分 ' + esc(String(bal)) + '</div>' +
              '</div>' +
              (a.platform_key === "huawei"
                 ? '<button class="ghost-btn" data-diag="' + esc(a.id) + '">诊断</button>'
                 : '') +
              '<button class="ghost-btn" data-ci="' + esc(a.id) + '">签到</button>' +
              '<button class="ghost-btn" data-del="' + esc(a.id) + '">删除</button>' +
            '</div>';
          }).join("");

          box.querySelectorAll("[data-ci]").forEach(function (b) {
            b.onclick = function () {
              b.disabled = true; b.textContent = "签到中…";
              api("/api/accounts/checkin", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ id: b.getAttribute("data-ci") })
              }).then(render).catch(function () { b.disabled = false; b.textContent = "签到"; });
            };
          });

          box.querySelectorAll("[data-diag]").forEach(function (b) {
            b.onclick = function () {
              b.disabled = true; b.textContent = "诊断中…";
              api("/api/huawei/diagnose", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ id: b.getAttribute("data-diag") })
              }).then(function (d) {
                var pre = document.getElementById("hwDiag");
                if (!pre) {
                  pre = document.createElement("pre");
                  pre.id = "hwDiag";
                  pre.style.cssText = "white-space:pre-wrap;word-break:break-all;font-size:11px;" +
                    "background:#0b0e14;border:1px solid #242a35;border-radius:8px;padding:8px;margin-top:8px;color:#9fb3c8";
                  box.parentNode.appendChild(pre);
                }
                // 注意：这是 Swift 多行字符串，JS 里要一个换行必须写「两个反斜杠 + n」。
                // 只写一个反斜杠加 n，Swift 会先把它解码成真实换行，JS 侧就成了字符串里的
                // 裸换行（未闭合）；写在注释里更狠——注释被截断，后半句变成代码，
                // 整段脚本抛 SyntaxError，账号管理面板会跟着整个不出现。
                pre.textContent = (d && d.renewNote ? "▶ " + d.renewNote + "\\n\\n" : "") +
                  JSON.stringify(d, null, 1);
                // 续期成功显绿、失败显橙，省得用户去 JSON 里找 authFailed
                pre.style.color = !d ? "" : (d.renewed ? "#37d67a" : (d.renewNote ? "#ffb347" : "#9fb3c8"));
              }).catch(function (e) {
                var pre = document.getElementById("hwDiag");
                if (pre) { pre.textContent = "诊断失败：" + e.message; }
              }).then(function () { b.disabled = false; b.textContent = "诊断"; });
            };
          });

          box.querySelectorAll("[data-del]").forEach(function (b) {
            b.onclick = function () {
              var id = b.getAttribute("data-del");
              if (!ARMED[id]) {
                ARMED[id] = true; b.textContent = "再点一次";
                setTimeout(function () { ARMED[id] = false; b.textContent = "删除"; }, 3000);
                return;
              }
              api("/api/accounts/delete", {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ id: id })
              }).then(render);
            };
          });
        }).catch(function () {
          var st = document.getElementById("acctState");
          if (st) { st.textContent = "读取失败"; }
        });
      }

      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", function () { setTimeout(mount, 900); });
      } else {
        setTimeout(mount, 900);
      }
    })();
    """

    private static let fetchShim = """
    (function () {
      if (window.__shbInstalled) { return; }
      window.__shbInstalled = true;
      var pending = {};
      window.__shbReply = function (id, status, body) {
        var p = pending[id];
        if (!p) { return; }
        delete pending[id];
        try {
          // 关键：body 可能已经是对象（原生侧把 JSON 内联进调用），
          // 直接塞进 Response 会被转成 "[object Object]"，r.json() 必然抛错。
          var text = (body == null) ? '{}' : (typeof body === 'string' ? body : JSON.stringify(body));
          p.resolve(new Response(text, {
            status: status || 200,
            headers: { 'Content-Type': 'application/json' }
          }));
        } catch (e) {
          try { p.resolve(new Response('{}', { status: 200 })); } catch (e2) { p.reject(e2); }
        }
      };
      window.SignHubApi = {
        insets: function () { return { top: 0, bottom: 0, left: 0, right: 0 }; },
        sysDark: function () { return false; },
        setSystemBars: function () {},
        openLogin: function (p) { post('login', p); },
        openAccounts: function () { post('accounts', ''); },
        openMultiAccounts: function (p) { post('accounts', p); },
        runAutoNow: function () { post('run', ''); },
        resetCreds: function (k) { post('reset', k); }
      };
      function post(ui, arg) {
        try { window.webkit.messageHandlers.shb.postMessage({ ui: ui, arg: String(arg || '') }); } catch (e) {}
      }
      // 在「设置 → 使用说明」底部显示版本号，方便核对装的是哪一版
      (function () {
        function paint() {
          var v = window.__SHB_VERSION || '';
          var box = document.getElementById('guideList');
          if (!v || !box || document.getElementById('shbVersion')) { return; }
          var el = document.createElement('div');
          el.id = 'shbVersion';
          el.className = 'muted small';
          el.style.cssText = 'margin:16px 4px 6px;opacity:.75';
          el.textContent = 'iOS 版 ' + v;
          // 右下角 ＋ 已删除，界面切换挪到这里（设置 → 使用说明 底部）
          var bar = document.createElement('div');
          bar.style.cssText = 'margin-top:8px;display:flex;gap:14px';
          [['native', '原生界面'], ['lite', '简版界面'], ['full', '原版界面']].forEach(function (pair) {
            var a = document.createElement('a');
            a.href = 'javascript:void(0)';
            a.textContent = pair[1];
            a.style.cssText = 'font-size:12px;color:#4c8dff';
            a.onclick = function () {
              try { window.webkit.messageHandlers.shb.postMessage({ ui: 'switchMode', arg: pair[0] }); } catch (e) {}
            };
            bar.appendChild(a);
          });
          el.appendChild(bar);
          // 顺带显示账号数：登录后如果这里是 0，说明凭据没存进去（原生侧问题）；
          // 如果 >0 但界面没卡片，才是网页渲染问题。
          fetch('/api/wb_accounts').then(function (r) { return r.json(); }).then(function (d) {
            if (d && Array.isArray(d.list)) {
              el.textContent = 'iOS 版 ' + v + ' · 账号 ' + d.list.length;
            }
          }).catch(function () {});
          // 再补一句状态诊断：P=平台数，R=其中就绪数。
          // 卡片显示「未配置」而这里 R>=1，就是渲染问题；R=0 才是数据问题。
          fetch('/api/status').then(function (r) { return r.json(); }).then(function (d) {
            var ps = (d && d.providers) || [];
            var ready = ps.filter(function (p) { return p.ready; }).length;
            el.textContent += ' · P' + ps.length + ' R' + ready;
          }).catch(function () {});
          box.parentNode.appendChild(el);
        }
        document.addEventListener('DOMContentLoaded', paint);
        setTimeout(paint, 1000);
        setTimeout(paint, 3000);
      })();
      var origFetch = window.fetch;
      window.fetch = function (input, init) {
        var url = (typeof input === 'string') ? input : ((input && input.url) || '');
        var idx = url.indexOf('/api/');
        if (idx < 0) { return origFetch.apply(window, arguments); }
        var method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
        var bodyText = (init && init.body) ? String(init.body) : '';
        var path = url.slice(idx);
        return new Promise(function (resolve, reject) {
          var id = 'r' + Date.now() + Math.random().toString(36).slice(2);
          pending[id] = { resolve: resolve, reject: reject };
          try {
            window.webkit.messageHandlers.shb.postMessage({ id: id, path: path, method: method, body: bodyText });
          } catch (e) {
            delete pending[id];
            reject(e);
          }
        });
      };
    })();
    """
}

struct WebShellContainer: UIViewRepresentable {
    let shell: WebShell

    func makeUIView(context: Context) -> WKWebView {
        shell.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
