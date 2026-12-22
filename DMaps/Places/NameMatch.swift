import Foundation

/// Whether two names are the same place's: Apple's name for it and Google's. They often differ a
/// little ("Mable's Smokehouse" / "Mable's Smokehouse & Banquet Hall", "Luckydog" / "Lucky Dog",
/// "Don Pancho Villa Rest." / "Don Pancho Villa", "Paloma Coffee & Bakery" / "Paloma Coffee &
/// Bakery, Williamsburg").
enum NameMatch {
    /// From 0 (nothing in common) to 1 (the same). `enough` and up is taken as the same place.
    static let enough = 0.6

    /// Words that say nothing about which place it is.
    private static let filler: Set<String> = [
        "the", "and", "of", "at", "a", "restaurant", "rest", "bar", "cafe", "nyc", "ny", "new", "york", "brooklyn",
        "williamsburg", "manhattan", "inc", "corp", "corporation", "co", "llc", "shop", "store", "east", "west", "village",
    ]

    private static func letters(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
    }

    private static func key(_ s: String) -> String {
        var n = letters(s)
        if n.hasPrefix("the ") { n.removeFirst(4) }
        return String(n.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static func words(_ s: String) -> [String] {
        let all = letters(s).replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let told = all.filter { !filler.contains($0) }
        return told.isEmpty ? all : told
    }

    /// The same word, give or take an ending ("cannoli" / "cannolis", "andrea" / "andreas").
    private static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        return short.count >= 4 && long.hasPrefix(short) && long.count - short.count <= 2
    }

    /// A name made ready to compare, worked out once: the map asks about the same few thousand
    /// names over and over as places come in (doing this each time cost most of every frame).
    private struct Ready { var key: String; var words: [String] }
    private static var ready: [String: Ready] = [:]
    private static let lock = NSLock()
    private static func prepared(_ s: String) -> Ready {
        lock.lock(); defer { lock.unlock() }
        if let r = ready[s] { return r }
        if ready.count > 20_000 { ready.removeAll(keepingCapacity: true) }
        let r = Ready(key: key(s), words: words(s))
        ready[s] = r
        return r
    }

    static func score(_ a: String, _ b: String) -> Double {
        let ra = prepared(a), rb = prepared(b)
        let ka = ra.key, kb = rb.key
        guard !ka.isEmpty, !kb.isEmpty else { return 0 }
        if ka == kb { return 1 }
        let (short, long) = ka.count <= kb.count ? (ka, kb) : (kb, ka)
        if short.count >= 4, long.hasPrefix(short) { return 0.9 }
        if short.count >= 5, long.contains(short) { return 0.8 }
        // Run together or spelled a little apart, but starting the same ("mokamo…" / "mokamo…").
        let shared = zip(ka, kb).prefix { $0 == $1 }.count
        if shared >= 6 || (shared >= 4 && Double(shared) >= Double(short.count) * 0.7) { return 0.7 }
        // Enough of the telling words in common.
        let wa = ra.words, wb = rb.words
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        let (few, many) = wa.count <= wb.count ? (wa, wb) : (wb, wa)
        let hits = few.filter { w in many.contains { same(w, $0) } }.count
        let part = Double(hits) / Double(few.count)
        // One word of two is thin ("pizza"), unless that word is most of the name.
        if part >= 1 { return few.count >= 2 || few[0].count >= 5 ? 0.75 : 0.5 }
        if part >= 0.5, hits >= 2 { return 0.6 }
        return 0
    }
}
