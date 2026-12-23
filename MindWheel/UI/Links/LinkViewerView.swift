import ImageIO
import MindWheelCore
import SwiftUI
import UIKit

/// Under an assistant reply: the Mac's previews of its options ("Review n options", `previews{id, titles}` of the
/// `session.get` item), or else what the reply links to ("Preview n links") and the files it names on the Mac.
/// `choose` sends one of the reply's options, as its own buttons do.
struct ReplyLinksCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    let session: String
    let reply: Int
    let text: String
    var previewsId: String?
    var previewTitles: [String] = []
    var options: [String] = []
    var canChoose = false
    var choose: (String) -> Void = { _ in }
    @State private var asking: PendingLink?

    var body: some View {
        switch ReplyPreviews.of(role: "assistant", text: text, previewsId: previewsId, titles: previewTitles) {
        case .slideshow(let id, let titles):
            card {
                Label(ChatPreviews.heading(titles.count), icon: "rectangle.on.rectangle.angled")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accent)
                ForEach(Array(titles.enumerated()), id: \.offset) { _, t in
                    Text(t).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button("Look at them") { navigate(.web(title: "Options", url: PreviewURL.make(delivery: id).absoluteString, preview: true)) }
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
            }
        case .links(let links, let files, _):
            card {
                Label(heading(links: links.count, files: files.count), icon: "rectangle.on.rectangle.angled")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(links.isEmpty ? Color.secondary : Brand.accent)
                ForEach(Array(links.enumerated()), id: \.offset) { i, l in
                    Button { open(links, i) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(icon: LinkSlides.symbol(l.kind))
                            Text(l.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .font(.footnote)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Preview \(l.title)")
                }
                ForEach(Array(files.enumerated()), id: \.offset) { _, f in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(icon: "desktopcomputer")
                        Text((f.title.flatMap { $0 != f.name ? "\($0) · " : nil } ?? "") + "On the Mac: \(f.name)")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if !files.isEmpty {
                    Text(files.count == 1 ? "It can be viewed here once MindWheel on the Mac is updated."
                                          : "They can be viewed here once MindWheel on the Mac is updated.")
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                if !links.isEmpty {
                    Button(links.count == 1 ? "Look at it" : "Look at them") { open(links, 0) }
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                }
            }
            .sheet(item: $asking) { OpenWhereSheet(link: $0, navigate: navigate) }
        case nil:
            EmptyView()
        }
    }

    private func heading(links: Int, files: Int) -> String {
        if links == 0 { return files == 1 ? "1 file on the Mac" : "\(files) files on the Mac" }
        return links == 1 ? "Preview 1 link" : "Preview \(links) links"
    }

    private func open(_ links: [ReplyLink], _ i: Int) {
        LinkOpener.open(links[i].url, inApp: .linkViewer(session: session, reply: reply, start: i), app: app, navigate: navigate) { asking = $0 }
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { c() }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.card, in: RoundedRectangle(cornerRadius: 14))
            .padding(.trailing, 24)
    }
}

/// Opens the Mac's previews of a waiting question (`previews{id, titles}`) in the preview web view, wherever the
/// question shows outside the transcript.
struct PreviewsButton: View {
    @Environment(\.navigate) private var navigate
    let previews: ChatPreviews

    var body: some View {
        Button {
            navigate(.web(title: "Options", url: PreviewURL.make(delivery: previews.id).absoluteString, preview: true))
        } label: {
            Label(previews.heading, icon: "rectangle.on.rectangle.angled")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.borderedProminent)
    }
}

/// What a reply links to, one slide each, to swipe through: pictures to pinch and double-tap to zoom, videos to play,
/// pages in a web view. The reply is item `reply` of `session`; the viewer starts on slide `start`. A slide that shows
/// one of the reply's options says which, and while the reply waits for an answer it can choose that option, as the
/// reply's own buttons do.
struct LinkViewerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let session: String
    let reply: Int
    var start = 0
    @State private var loaded: Loaded?
    @State private var error: String?
    @State private var gone = false
    @State private var sending = false
    @State private var wanted: String?
    @State private var asked = false

    struct Loaded: Equatable {
        var text: String
        var answerable: Bool
    }

    var body: some View {
        Group {
            if let loaded {
                let links = ReplyLinks.of(loaded.text).links
                if let wanted, !links.contains(where: { $0.url == wanted }) {
                    LinkSlide(link: ReplyLink(wanted, ReplyLinks.fallbackTitle(wanted), ReplyLinks.kind(wanted)))
                } else if links.isEmpty {
                    List { ListEmptyState(text: "This reply links to nothing the phone can show.", systemImage: "link") }
                } else {
                    let options = ReplyLinks.choicesOf(loaded.text)?.options ?? []
                    let trailing = ReplyLinks.trailingChoices(loaded.text)
                    LinkSlides(links: links, start: wanted.flatMap { w in links.firstIndex { $0.url == w } } ?? start, options: options, sending: sending,
                               canChoose: { o in loaded.answerable && app.sendLock == nil && (trailing?.options.contains(o) ?? false) },
                               choose: { o in if let t = trailing { Task { await send(t.answer([o])) } } })
                }
            } else if gone {
                List { ListEmptyState(text: "This session is gone: it was deleted on the Mac.", systemImage: "archivebox") }
            } else if let error {
                List { ErrorRetry(message: error) { Task { await load() } } }
            } else {
                List { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .navigationTitle("Preview")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(session)#\(reply)#\(app.refresh)") {
            if !asked {
                asked = true
                wanted = LinkViewerStart.take(session: session, reply: reply)
            }
            await load()
            for await (name, data) in app.events.stream() where name == "session.changed" && data.text("id") == session { await load() }
        }
    }

    private func load() async {
        do {
            let r = try await app.call("session.get", jsonOf(("id", session), ("since", 0)))
            let items = r.objects("items")
            let roles = items.map { $0.string("role") ?? "status" }
            let texts = items.map { $0.string("text") ?? "" }
            let at = roles.indices.contains(reply) && roles[reply] == "assistant" ? reply : roles.lastIndex(of: "assistant")
            guard let at else {
                error = "This reply isn't in the session any more."
                loaded = nil
                return
            }
            let info = r.obj("session").map(SessionInfo.parse)
            let busy = r.obj("session").bool("busy") == true
            loaded = Loaded(text: texts[at], answerable: ReplyLinks.answerable(roles: roles, texts: texts, at: at, busy: busy,
                                                                               leftBehind: info?.questionLeftBehind == true,
                                                                               asking: info?.asking, features: app.features))
            error = nil
        } catch is CancellationError {
        } catch {
            if SessionArchive.shared.goneIf(session, error) {
                gone = true
            } else if loaded == nil {
                self.error = error.userMessage
            }
        }
    }

    private func send(_ text: String) async {
        sending = true
        defer { sending = false }
        do {
            _ = try await app.call("session.send", jsonOf(("id", session), ("text", text)))
            dismiss()
        } catch {
            if !SessionArchive.shared.goneIf(session, error) { app.problem(error) }
        }
    }
}

/// The slides, with a bar on top: the slide's title and site, Open in Safari and a menu with Copy link, then n/N
/// with arrows. Swipe between slides; a zoomed picture keeps the swipe for panning.
struct LinkSlides: View {
    @Environment(AppModel.self) private var app
    let links: [ReplyLink]
    let start: Int
    let options: [ChoiceOption]
    let sending: Bool
    let canChoose: (ChoiceOption) -> Bool
    let choose: (ChoiceOption) -> Void
    @State private var page = 0
    @State private var started = false

    static func symbol(_ kind: LinkKind) -> String {
        switch kind {
        case .image: return "photo"
        case .video: return "film"
        case .page: return "globe"
        }
    }

    var body: some View {
        let current = links[min(max(page, 0), links.count - 1)]
        VStack(spacing: 0) {
            bar(current)
            TabView(selection: $page) {
                ForEach(Array(links.enumerated()), id: \.offset) { i, link in
                    VStack(spacing: 0) {
                        if let o = ReplyLinks.optionFor(link.title, link.url, options) {
                            OptionStrip(option: o, canChoose: canChoose(o), sending: sending) { choose(o) }
                                .padding(.horizontal, 12)
                                .padding(.bottom, 8)
                        }
                        LinkSlide(link: link)
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .onAppear {
            if !started {
                started = true
                page = min(max(start, 0), links.count - 1)
            }
        }
    }

    private func bar(_ link: ReplyLink) -> some View {
        VStack(spacing: 2) {
            HStack(alignment: .center, spacing: 8) {
                Image(icon: Self.symbol(link.kind)).foregroundStyle(Brand.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(link.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    if let site = ReplyLinks.site(link.url) { Text(site).font(.caption).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeInOut(duration: 0.2), value: link)
                Button { LinkOpener.openOutside(link.url, app) } label: { Image(icon: "safari") }
                    .accessibilityLabel("Open in Safari")
                Menu {
                    Button { LinkOpener.openOutside(link.url, app) } label: { Label("Open in Safari", icon: "safari") }
                    Button {
                        UIPasteboard.general.string = link.url
                    } label: { Label("Copy link", icon: "doc.on.doc") }
                } label: { Image(icon: "ellipsis.circle") }
                .accessibilityLabel("More")
            }
            if links.count > 1 {
                HStack(spacing: 16) {
                    Button { withAnimation { page -= 1 } } label: { Image(icon: "chevron.left") }
                        .disabled(page <= 0)
                        .accessibilityLabel("Previous")
                    Text(verbatim: "\(page + 1)/\(links.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Button { withAnimation { page += 1 } } label: { Image(icon: "chevron.right") }
                        .disabled(page >= links.count - 1)
                        .accessibilityLabel("Next")
                }
                .frame(minHeight: 36)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}

/// Which of the reply's options this slide shows, and, while the reply waits for an answer, a button to choose it.
struct OptionStrip: View {
    let option: ChoiceOption
    let canChoose: Bool
    let sending: Bool
    let choose: () -> Void

    var body: some View {
        FlowLayout(spacing: 10, lineSpacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Option").font(.caption2).foregroundStyle(.secondary)
                Text(option.label + (option.recommended ? " · Recommended" : "")).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 40)
            if canChoose {
                Button(action: choose) { Text(sending ? "Sending…" : "Choose \(option.label)") }
                    .buttonStyle(.borderedProminent)
                    .disabled(sending)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Brand.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// One slide: a picture, a video in a small page, or the page itself.
struct LinkSlide: View {
    let link: ReplyLink
    @State private var attempt = 0

    var body: some View {
        switch link.kind {
        case .image: PictureSlide(link: link)
        case .video: ZoomingWebPage(url: link.url, html: WebZoom.videoPage(link.url), attempt: $attempt)
        case .page: ZoomingWebPage(url: link.url, html: nil, attempt: $attempt)
        }
    }
}

/// What a picture link turned out to be once fetched.
enum Picture {
    case loading
    case image(UIImage)
    /// An SVG, or a picture the phone can't decode: the web view draws it from the URL, zoomable.
    case web(String)
    /// Not a picture after all: the link shows as a page.
    case page
    case failed(String)
}

struct PictureSlide: View {
    let link: ReplyLink
    @State private var picture: Picture = .loading
    @State private var attempt = 0
    @State private var webAttempt = 0

    var body: some View {
        Group {
            switch picture {
            case .loading:
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView().progressViewStyle(.linear)
                    Text("Loading the picture…").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
            case .image(let img):
                ZoomableImage(image: img, title: link.title)
            case .web(let url):
                ZoomingWebPage(url: url, html: WebZoom.picturePage(url), attempt: $webAttempt)
            case .page:
                ZoomingWebPage(url: link.url, html: nil, attempt: $webAttempt)
            case .failed(let why):
                ScrollView {
                    SlideProblem(title: "Couldn't load the picture", why: why, url: link.url) { attempt += 1 }
                        .padding(.horizontal, 16)
                }
            }
        }
        .task(id: "\(link.url)#\(attempt)") {
            picture = .loading
            picture = await PictureLoader.load(link.url)
        }
    }
}

/// Fetches a picture link as a browser would (a browser's user agent, image types accepted, redirects followed), from
/// the file itself when the link is a page about it (`ReplyLinks.directUrl`); an `http` link is tried over https.
/// What came back is told by its bytes, not the type the site claims.
enum PictureLoader {
    static let maxBytes = 40 * 1024 * 1024
    static let maxSide = 4096
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func load(_ url: String) async -> Picture {
        let direct = ReplyLinks.directUrl(url)
        let target = direct.lowercased().hasPrefix("http://") ? "https://" + direct.dropFirst(7) : direct
        guard let u = URL(string: target) else { return .failed("That isn't a link the phone can open.") }
        var request = URLRequest(url: u, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return .failed("The site answered \(http.statusCode).") }
            if data.count > maxBytes { return .failed("It's too big to show here.") }
            let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")
            switch Sniffed.of(data, contentType: type) {
            case .html: return .page
            case .svg: return .web(target)
            default: return decode(data).map { .image($0) } ?? .web(target)
            }
        } catch is CancellationError {
            return .loading
        } catch {
            let m = error.localizedDescription
            return .failed(m.isEmpty ? "It couldn't be fetched." : m)
        }
    }

    /// A still picture scaled down to at most `maxSide`, or an animated one when it has several frames.
    static func decode(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        if count > 1 {
            var frames: [UIImage] = []
            var duration = 0.0
            for i in 0..<min(count, 300) {
                guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
                frames.append(UIImage(cgImage: cg))
                let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let webp = props?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
                let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] ?? gif?[kCGImagePropertyGIFDelayTime]
                    ?? webp?[kCGImagePropertyWebPUnclampedDelayTime] ?? webp?[kCGImagePropertyWebPDelayTime]) as? Double ?? 0.1
                duration += max(delay, 0.02)
            }
            if frames.count > 1 { return UIImage.animatedImage(with: frames, duration: duration) }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Pinch to zoom (up to 5×) and pan, double-tap to zoom in where tapped or back out. At 1× a swipe is left to the
/// slideshow.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let title: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.isAccessibilityElement = true
        view.accessibilityLabel = title
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            view.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            view.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        context.coordinator.imageView = view
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        tap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(tap)
        if image.images != nil { view.startAnimating() }
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        if context.coordinator.imageView?.image !== image {
            scroll.setZoomScale(1, animated: false)
            context.coordinator.imageView?.image = image
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView, let view = imageView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = g.location(in: view)
                let scale: CGFloat = 2.5
                let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}
