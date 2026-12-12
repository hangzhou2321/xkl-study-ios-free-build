import SwiftUI
import WebKit
import PDFKit
import UIKit

enum OriginalPracticeSubject: String {
    case circuit, mechanics, math, power, computer

    static let offersQuestionFirst = Bundle.main.url(forResource: "question-coach", withExtension: "js",
                                                       subdirectory: "OriginalPractice") != nil
    var shortTitle: String {
        switch self {
        case .circuit: return "电路"
        case .mechanics: return "力学"
        case .math: return "数学"
        case .power: return "电力系统"
        case .computer: return "计算机"
        }
    }
}

@MainActor
struct OriginalPracticeView: View {
    let subject: OriginalPracticeSubject
    var singleQueue = false
    var priorComputer: ProfessionalQuestionEngine? = nil
    var onLearningChanged: (Bool) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PracticeHost(subject: subject, singleQueue: singleQueue, priorComputer: priorComputer, leave: { dismiss() }, learning: onLearningChanged)
            .id(subject.rawValue)
            .interactiveDismissDisabled(true)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
    }
}

@MainActor
private struct PracticeHost: UIViewControllerRepresentable {
    let subject: OriginalPracticeSubject
    let singleQueue: Bool
    let priorComputer: ProfessionalQuestionEngine?
    let leave: () -> Void
    let learning: (Bool) -> Void

    func makeUIViewController(context: Context) -> PracticeController {
        PracticeController(subject: subject, singleQueue: singleQueue, priorComputer: priorComputer,
                           leave: leave, learning: learning)
    }

    func updateUIViewController(_ controller: PracticeController, context: Context) {}

    static func dismantleUIViewController(_ controller: PracticeController, coordinator: ()) {
        controller.tearDown()
    }
}

// No read access to file:// is granted to WebKit. Relative links use one private origin
// whose only backing directory is the read-only resource folder in the signed bundle.
@MainActor
private final class PracticeResources: NSObject, WKURLSchemeHandler {
    static let scheme = "study-originals"
    private let root: URL
    private let types = ["html":"text/html", "htm":"text/html", "png":"image/png",
                         "webp":"image/webp", "jpg":"image/jpeg", "jpeg":"image/jpeg",
                         "gif":"image/gif", "svg":"image/svg+xml", "pdf":"application/pdf",
                         "css":"text/css", "js":"application/javascript",
                         "woff":"font/woff", "woff2":"font/woff2"]
    private let policy = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src study-originals: data:; font-src 'self'; connect-src 'none'; frame-src 'none'; worker-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'"

    override init() {
        root = Bundle.main.bundleURL.appendingPathComponent("OriginalPractice", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        super.init()
    }

    func home(_ subject: OriginalPracticeSubject, singleQueue: Bool = false) -> URL? {
        var u = URLComponents()
        u.scheme = Self.scheme
        u.host = "bundle"
        u.path = subject == .math ? "/math-practice.html" : (singleQueue ? "/single-practice.html" : "/course.html")
        u.queryItems = [URLQueryItem(name: "nativeSubject", value: subject.rawValue)]
        return u.url
    }

    func file(_ url: URL) -> URL? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == Self.scheme, c.host == "bundle", c.user == nil,
              c.password == nil, c.port == nil, let path = c.percentEncodedPath.removingPercentEncoding,
              path.hasPrefix("/"), !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.value < 32 })
        else { return nil }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let f = parts.reduce(root) { $0.appendingPathComponent(String($1), isDirectory: false) }
            .standardizedFileURL.resolvingSymlinksInPath()
        guard f.path.hasPrefix(root.path + "/"), types[f.pathExtension.lowercased()] != nil,
              FileManager.default.isReadableFile(atPath: f.path) else { return nil }
        return f
    }

    func page(_ url: URL) -> URL? {
        guard let f = file(url), ["html","htm","png","jpg","jpeg","webp","gif","pdf"].contains(f.pathExtension.lowercased()) else { return nil }
        return f
    }

    // A page can replace its query/hash while moving between questions or cards.
    // Only that portion of the bookmark may change; never trust a different document.
    func sameDocumentLocation(_ reported: String?, as original: URL) -> URL? {
        guard let reported, reported.utf8.count <= 32_768, let url = URL(string: reported),
              let oldFile = page(original), let newFile = page(url), oldFile == newFile
        else { return nil }
        return url
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard task.request.httpMethod == nil || task.request.httpMethod == "GET",
              let u = task.request.url, let f = file(u), let mime = types[f.pathExtension.lowercased()]
        else { task.didFailWithError(URLError(.noPermissionsToReadFile)); return }
        do {
            var data = try Data(contentsOf: f, options: .mappedIfSafe)
            if mime == "text/html" {
                guard var html = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
                let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
                // The older index pages use HTML's implicit head.
                if let head = html.range(of: #"<head(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
                    html.insert(contentsOf: csp, at: head.upperBound)
                } else if let tag = html.range(of: #"<html(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
                    html.insert(contentsOf: "<head>" + csp, at: tag.upperBound)
                } else {
                    let index = html.range(of: #"<!doctype\s+html[^>]*>"#, options: [.regularExpression, .caseInsensitive])?.upperBound ?? html.startIndex
                    html.insert(contentsOf: "<head>" + csp, at: index)
                }
                data = Data(html.utf8)
            }
            let response = URLResponse(url: u, mimeType: mime, expectedContentLength: data.count,
                                       textEncodingName: mime == "text/html" ? "utf-8" : nil)
            task.didReceive(response); task.didReceive(data); task.didFinish()
        } catch { task.didFailWithError(error) }
    }

    // Each small request above completes synchronously on the main actor; PDF documents
    // are opened natively by URL and are not copied into the web content process.
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

@MainActor
private final class PracticeMessages: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    weak var owner: PracticeController?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let owner else { replyHandler(nil, "练习页面已经关闭。"); return }
        owner.receiveReview(message, reply: replyHandler)
    }
}

@MainActor
private final class PracticeController: UIViewController, WKNavigationDelegate, WKUIDelegate, PDFViewDelegate {
    private struct Place {
        var url: URL
        var scroll: CGPoint = .zero
        var pdfIndex: Int?
    }
    private enum Move { case next, back, home }
    private let subject: OriginalPracticeSubject
    private let singleQueue: Bool
    private let leave: () -> Void
    private let learning: (Bool) -> Void
    private let resources = PracticeResources()
    private let messages = PracticeMessages()
    private let panel = UIView(), notice = UILabel()
    private let back = UIButton(type: .system), homeButton = UIButton(type: .system)
    private var web: WKWebView?
    private var pdf: PDFView?
    private var store: OriginalPracticeStorage?
    private var stack: [Place] = []
    private var position: Place?
    private var permittedLoad: URL?
    private var activeNavigation: WKNavigation?
    private var blocked = false
    private var transitioning = false
    private var learningActive = false
    private var documentReady = false
    private var cardOpen = false

    private let priorComputer: ProfessionalQuestionEngine?

    init(subject: OriginalPracticeSubject, singleQueue: Bool, priorComputer: ProfessionalQuestionEngine?,
         leave: @escaping () -> Void, learning: @escaping (Bool) -> Void) {
        self.priorComputer = priorComputer
        self.subject = subject; self.singleQueue = singleQueue; self.leave = leave; self.learning = learning
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Use init(subject:leave:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let close = UIButton(type: .system)
        back.setTitle("返回", for: .normal)
        homeButton.setTitle(subject.shortTitle + "首页", for: .normal)
        close.setTitle("退出练习", for: .normal)
        back.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        homeButton.addTarget(self, action: #selector(goHome), for: .touchUpInside)
        close.addTarget(self, action: #selector(closeScreen), for: .touchUpInside)
        let tools = UIStackView(arrangedSubviews: [back,homeButton,UIView(),close])
        tools.axis = .horizontal; tools.alignment = .fill; tools.spacing = 16
        tools.isLayoutMarginsRelativeArrangement = true
        tools.layoutMargins = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        let layout = UIStackView(arrangedSubviews: [tools,panel])
        layout.axis = .vertical; layout.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(layout)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([layout.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: safe.trailingAnchor), layout.topAnchor.constraint(equalTo: safe.topAnchor),
            layout.bottomAnchor.constraint(equalTo: safe.bottomAnchor),tools.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)])
        if singleQueue { layout.removeArrangedSubview(tools); tools.removeFromSuperview() }
        notice.textAlignment = .center; notice.numberOfLines = 0; notice.textColor = .label
        notice.font = .preferredFont(forTextStyle: .body); notice.backgroundColor = .systemBackground
        notice.adjustsFontForContentSizeCategory = true
        notice.isHidden = true; install(notice)
        do {
            store = try OriginalPracticeStorage()
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            config.dataDetectorTypes = []
            config.setURLSchemeHandler(resources, forURLScheme: PracticeResources.scheme)
            messages.owner = self; config.userContentController.add(messages, name: "originalPracticeStore")
            config.userContentController.add(messages, name: "originalPracticeLearning")
            config.userContentController.addScriptMessageHandler(messages, contentWorld: .page, name: "originalPracticeReview")
            let w = WKWebView(frame: .zero, configuration: config)
            w.allowsLinkPreview = false; w.allowsBackForwardNavigationGestures = false
            w.navigationDelegate = self; w.uiDelegate = self
            web = w; install(w)
            guard let url = resources.home(subject, singleQueue: singleQueue), resources.page(url) != nil else {
                fail("当前安装包没有这门课的原题练习。请使用带原题的完整安装包。", terminal: true)
                return
            }
            open(Place(url: url), move: .home)
        } catch { fail("无法读取原题练习记录，未开始本次练习。\n\(error.localizedDescription)", terminal: true) }
    }

    private func install(_ v: UIView) {
        v.translatesAutoresizingMaskIntoConstraints = false; panel.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: panel.topAnchor),v.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: panel.leadingAnchor),v.trailingAnchor.constraint(equalTo: panel.trailingAnchor)])
    }

    private func fail(_ message: String, terminal: Bool = false) {
        documentReady = false; setLearning(false)
        if terminal {
            blocked = true; permittedLoad = nil; web?.isUserInteractionEnabled = false
            web?.evaluateJavaScript("window.__originalPracticeStorageAbort?.()", completionHandler: nil)
            web?.stopLoading()
        }
        transitioning = false; notice.text = message; notice.isHidden = false; panel.bringSubviewToFront(notice)
        back.isEnabled = !blocked && !stack.isEmpty; homeButton.isEnabled = !blocked
    }

    @objc private func goBack() { if let last = stack.last { request(last, move: .back) } }
    @objc private func goHome() { if let url = resources.home(subject, singleQueue: singleQueue) { request(Place(url: url), move: .home) } }
    @objc private func closeScreen() {
        documentReady = false; setLearning(false)
        guard !blocked, let w = web, !w.isHidden, w.url != nil else { leave(); return }
        view.endEditing(true)
        w.evaluateJavaScript("void 0") { [weak self] _,_ in
            // A pending bridge write may have reported an error during this drain.
            guard let self, !self.blocked else { return }
            self.leave()
        }
    }

    private func request(_ dest: Place, move: Move) {
        guard !blocked, !transitioning else { return }
        // Drain earlier input posts and save the live SPA location, not merely the
        // URL used to enter this page. open() captures scroll/PDF position separately.
        transitioning = true
        if let w = web, !w.isHidden, w.url != nil {
            let outgoing = position?.url
            w.evaluateJavaScript("window.location.href") { [weak self, weak w] value,_ in
                guard let self, let w, self.web === w, !self.blocked else { return }
                if move == .next, let outgoing, self.position?.url == outgoing {
                    let live = self.resources.sameDocumentLocation(value as? String, as: outgoing)
                        ?? self.resources.sameDocumentLocation(w.url?.absoluteString, as: outgoing)
                    if let live { self.position?.url = live }
                }
                self.open(dest, move: move)
            }
        } else { open(dest, move: move) }
    }

    private func open(_ dest: Place, move: Move) {
        guard !blocked, let w = web, let s = store else { return }
        documentReady = false; cardOpen = false; setLearning(false)
        guard let f = resources.page(dest.url) else {
            if move == .home { fail("当前安装包缺少本地课程目录。请退出练习，使用包含课程资料的完整安装包。") }
            else { fail("找不到这份练习资料，请返回科目首页。") }
            return
        }
        if move == .next, var current = position {
            if let pdf, let doc = pdf.document, let page = pdf.currentPage { current.pdfIndex = doc.index(for: page) }
            else { current.scroll = w.scrollView.contentOffset }
            stack.append(current)
        } else if move == .back { _ = stack.popLast() }
        else if move == .home { stack.removeAll() }
        position = dest; transitioning = false; back.isEnabled = !stack.isEmpty
        notice.isHidden = true; homeButton.isEnabled = true
        pdf?.removeFromSuperview(); pdf = nil; permittedLoad = nil; activeNavigation = nil; w.stopLoading()
        if f.pathExtension.lowercased() == "pdf" {
            w.isHidden = true
            guard let doc = PDFDocument(url: f), doc.pageCount > 0 else { fail("PDF 无法读取，请返回题页。"); return }
            let reader = PDFView()
            reader.displayMode = .singlePageContinuous; reader.displayDirection = .vertical; reader.autoScales = true
            reader.delegate = self; reader.document = doc
            pdf = reader; install(reader); panel.layoutIfNeeded()
            let fragment = URLComponents(url: dest.url, resolvingAgainstBaseURL: false)?.fragment ?? ""
            let pageText = fragment.split(separator: "&").first(where: { $0.hasPrefix("page=") })
            let requested = pageText.flatMap { Int($0.dropFirst(5)) } ?? 1
            let index = dest.pdfIndex ?? (min(max(requested,1),doc.pageCount) - 1)
            if let page = doc.page(at: index) { reader.go(to: page) }
            documentReady = true; setLearning(true)
            return
        }
        do {
            let controller = w.configuration.userContentController
            controller.removeAllUserScripts()
            controller.addUserScript(WKUserScript(source: try s.bootstrapScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            if subject == .computer, let priorComputer, s.values["single-problem-v1:computer"] == nil {
                let script = try computerCheckpoint(priorComputer)
                controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            }
            w.isHidden = false; w.isUserInteractionEnabled = false; permittedLoad = dest.url
            activeNavigation = w.load(URLRequest(url: dest.url, cachePolicy: .reloadIgnoringLocalCacheData))
        } catch { fail("无法恢复本次练习的答题和草稿记录，已停止加载。\n\(error.localizedDescription)", terminal: true) }
    }

    /// Only the matching, locally bundled questions may reuse native progress.
    /// The reader verifies prompt, option IDs/text and answer before using each entry.
    private func computerCheckpoint(_ engine: ProfessionalQuestionEngine) throws -> String {
        let record = engine.record
        var items: [String: Any] = [:]
        let last = Dictionary(record.attempts.map { ($0.questionID, $0) }, uniquingKeysWith: { _, latest in latest })
        for (id, attempt) in last {
            guard let original = record.definitions[attempt.definitionID] else { continue }
            items[id] = [
                "prompt": original.prompt, "options": original.options.map { [$0.id, $0.text] },
                "answer": original.answer.sorted(), "at": Int64(attempt.at.timeIntervalSince1970 * 1000),
                "dueDay": attempt.dueDay, "passed": attempt.independent && attempt.isCorrect
            ] as [String: Any]
        }
        var seed: [String: Any] = ["items": items]
        if let draft = engine.presentation, let question = engine.currentQuestion {
            seed["draft"] = [
                "id": draft.questionID, "prompt": question.prompt,
                "options": question.options.map { [$0.id, $0.text] }, "answer": question.answer.sorted(),
                "answers": draft.selectedOptions, "order": draft.optionOrder,
                "helped": draft.helped, "submitted": draft.resultAttemptID != nil
            ] as [String: Any]
        }
        let data = try JSONSerialization.data(withJSONObject: seed)
        return "window.__computerCheckpoint = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('" +
            data.base64EncodedString() + "'), c => c.charCodeAt(0))));"
    }

    func receive(_ message: WKScriptMessage) {
        guard !blocked, message.webView === web,
              message.frameInfo.isMainFrame, let source = message.frameInfo.request.url,
              let file = resources.page(source), ["html","htm"].contains(file.pathExtension.lowercased()) else { return }
        if message.name == "originalPracticeLearning" {
            guard ["course.html","single-practice.html","math-practice.html"].contains(file.lastPathComponent), let here = position?.url,
                  resources.page(here) == file, let value = message.body as? Bool else { return }
            cardOpen = value
            if documentReady { setLearning(value) }
            return
        }
        guard message.name == "originalPracticeStore",
              let data = message.body as? [String: Any], let key = data["key"] as? String,
              let value = data["value"], value is NSNull || value is String, let store else { return }
        do { try store.apply(key: key, value: value as? String) }
        catch { fail("练习记录未能保存，已暂停作答。请退出后重开；本次未保存的操作不能计入完成。\n\(error.localizedDescription)", terminal: true) }
    }

    func receiveReview(_ message: WKScriptMessage, reply: (Any?, String?) -> Void) {
        guard !blocked, !transitioning, documentReady, message.webView === web, message.frameInfo.isMainFrame,
              let source = message.frameInfo.request.url, let file = resources.page(source),
              ["single-practice.html", "math-practice.html"].contains(file.lastPathComponent),
              let here = position?.url, resources.page(here) == file,
              let body = message.body as? String, body.utf8.count <= 4096 else {
            reply(nil, "当前页面无法计算复测。")
            return
        }
        do {
            let input = try JSONDecoder().decode(OriginalPracticeReview.Input.self, from: Data(body.utf8))
            let data = try JSONEncoder().encode(input.reviewed())
            reply(String(decoding: data, as: UTF8.self), nil)
        } catch {
            reply(nil, "复测记录无法计算，原记录已保留。")
        }
    }

    private func setLearning(_ active: Bool) {
        guard learningActive != active else { return }
        learningActive = active; learning(active)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !blocked, let url = action.request.url, resources.page(url) != nil else { decisionHandler(.cancel); return }
        if let target = action.targetFrame, !target.isMainFrame { decisionHandler(.cancel); return }
        if action.targetFrame != nil, url == permittedLoad {
            permittedLoad = nil; decisionHandler(.allow); return
        }
        guard action.sourceFrame.isMainFrame else { decisionHandler(.cancel); return }
        decisionHandler(.cancel)
        request(Place(url: url), move: .next)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if !blocked, action.sourceFrame.isMainFrame, let u = action.request.url, resources.page(u) != nil {
            request(Place(url: u), move: .next)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === activeNavigation, let pos = position, let f = resources.page(pos.url) else { return }
        if pos.scroll != .zero { webView.scrollView.setContentOffset(pos.scroll, animated: false) }
        guard ["html","htm"].contains(f.pathExtension.lowercased()) else {
            webView.isUserInteractionEnabled = true; documentReady = true; setLearning(true); return
        }
        webView.evaluateJavaScript("window.__originalPracticeStorageReady === true") { [weak self] value,_ in
            guard let self, navigation === self.activeNavigation, !self.blocked else { return }
            if (value as? Bool) == true {
                webView.isUserInteractionEnabled = true; self.documentReady = true
                self.setLearning(["course.html","single-practice.html","math-practice.html"].contains(f.lastPathComponent) ? self.cardOpen : true)
            }
            else { self.fail("原题练习的记录保护未能启动，已停止作答。请退出后重开。", terminal: true) }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { navigationFailure(navigation, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { navigationFailure(navigation, error) }
    private func navigationFailure(_ nav: WKNavigation?, _ error: Error) {
        guard nav === activeNavigation, !blocked, (error as NSError).code != NSURLErrorCancelled else { return }
        fail("这页资料没有加载成功。可以返回或再点科目首页。")
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if !blocked && !webView.isHidden { fail("练习页面已关闭。点科目首页可从已保存的记录继续。") }
    }

    // Local PDFs are study material, not another route to the system browser or remote documents.
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {}

    func tearDown() {
        documentReady = false; setLearning(false)
        web?.stopLoading(); web?.uiDelegate = nil; web?.navigationDelegate = nil
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "originalPracticeStore")
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "originalPracticeLearning")
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "originalPracticeReview", contentWorld: .page)
        messages.owner = nil
    }
}
