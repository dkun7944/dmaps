import Foundation

/// A place's menu and its booking page, read off its own website. (Google's API has no link for
/// either: only whether a place takes reservations.) The site's front page is fetched once and its
/// links looked through: for booking, a link to one of the reservation services, or one that says
/// "reserve"; for the menu, a link that says "menu".
enum SiteLinks {
    struct Found: Equatable { var menu: URL?; var reserve: URL? }

    private static let bookingHosts = ["resy.com", "opentable.com", "exploretock.com", "sevenrooms.com", "tablein.com",
                                       "yelp.com/reservations", "tableagent.com", "bookatable", "getbento.com/reservations"]

    /// Nil: the site couldn't be read (worth another try another time).
    static func find(_ site: URL) async -> Found? {
        // Google often gives a site's plain http address, which iOS won't load.
        var secure = URLComponents(url: site, resolvingAgainstBaseURL: false)
        if secure?.scheme == "http" { secure?.scheme = "https" }
        var req = URLRequest(url: secure?.url ?? site, timeoutInterval: 8)
        // Some sites turn away anything that doesn't say it's a browser.
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                     forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), data.count < 3_000_000,
              (resp as? HTTPURLResponse).map({ $0.statusCode < 400 }) ?? true,
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return await Task.detached(priority: .utility) { read(html, base: resp.url ?? site) }.value
    }

    /// Internal so it can be tried on saved pages.
    static func read(_ html: String, base: URL) -> Found {
        var found = Found()
        var said: (menu: URL?, reserve: URL?) = (nil, nil)
        let anchor = try! NSRegularExpression(pattern: #"<a\b[^>]*?href\s*=\s*["']([^"'#][^"']*)["'][^>]*>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
        let tags = try! NSRegularExpression(pattern: "<[^>]+>")
        let ns = html as NSString
        for m in anchor.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let href = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespaces)
            let lower = href.lowercased()
            guard !lower.hasPrefix("mailto:"), !lower.hasPrefix("tel:"), !lower.hasPrefix("javascript:"),
                  let url = URL(string: href, relativeTo: base)?.absoluteURL, url.scheme?.hasPrefix("http") == true else { continue }
            let inner = ns.substring(with: m.range(at: 2))
            let text = tags.stringByReplacingMatches(in: inner, range: NSRange(location: 0, length: (inner as NSString).length), withTemplate: " ")
                .lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let whole = url.absoluteString.lowercased()
            if found.reserve == nil, bookingHosts.contains(where: whole.contains) { found.reserve = url }
            if said.reserve == nil, text.count < 40, text.contains("reserv") || text.contains("book a table") || text.contains("book now") { said.reserve = url }
            if said.menu == nil, text.count < 30, text.contains("menu") || url.path.lowercased().contains("menu") { said.menu = url }
        }
        // A booking widget's address anywhere in the page (a button made by a script has no link).
        if found.reserve == nil {
            let widget = try! NSRegularExpression(pattern: #"https?://(?:www\.)?(?:resy\.com/cities/[^"'\s<>\\]+|opentable\.com/(?:r/|restref/)[^"'\s<>\\]+|exploretock\.com/[^"'\s<>\\]+)"#, options: [.caseInsensitive])
            if let m = widget.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) {
                found.reserve = URL(string: ns.substring(with: m.range).replacingOccurrences(of: "&amp;", with: "&"))
            }
        }
        found.reserve = found.reserve ?? said.reserve
        found.menu = said.menu
        return found
    }
}
