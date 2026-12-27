import Foundation

/// Saved places: a JSON file in Application Support, with a copy in iCloud (see `CloudSaved`) that
/// outlives the app being deleted and follows the Apple account to another phone. Each favorite
/// stores the whole place, so the list and its pins show without any network calls.
final class Favorites {
    static let shared = Favorites()
    static let didChange = Notification.Name("FavoritesDidChange")

    private(set) var places: [Place] = []
    private static let file: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("favorites.json")
    }()
    private var file: URL { Self.file }

    /// The saved file, read and decoded off the main thread from the moment the app starts
    /// (`preload()`). Whoever first asks for the favorites then waits only for what's left of that,
    /// usually nothing, rather than for the whole read: it was 17 ms of the first tap that opened a
    /// place, on the main thread.
    private static let stored: () -> [Place]? = {
        final class Box: @unchecked Sendable { var places: [Place]? }
        let box = Box(), done = DispatchGroup()
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            if let data = try? Data(contentsOf: file) { box.places = try? JSONDecoder().decode([Place].self, from: data) }
            done.leave()
        }
        return {
            done.wait()
            return box.places
        }
    }()

    /// Starts reading the saved places in the background. Called first thing at launch.
    static func preload() { _ = stored }

    private init() {
        if let saved = Self.stored() {
            places = saved
        } else if PlacesAPI.isDemo && Self.bundledImport().isEmpty {
            places = DemoPlaces.all.filter { ["demo-abraco", "demo-veselka"].contains($0.id) }
        }
        importFromGoogle()
        if !PlacesAPI.isDemo {
            merge(fresh: Self.stored() == nil)
            NotificationCenter.default.addObserver(forName: CloudSaved.changed, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.merge(fresh: false) else { return }
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
        }
    }

    // MARK: iCloud

    /// Places unsaved on purpose: they stay unsaved on every phone, and after a reinstall (which
    /// brings the whole Google import back in).
    private var removed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "removedSavedIDs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "removedSavedIDs") }
    }

    /// Brings this phone and iCloud to the same list: everything saved on either, less what was
    /// unsaved on either. `fresh`: nothing was saved on this phone yet (a new install), so iCloud's
    /// order is the order. True if this phone's list changed.
    @discardableResult
    private func merge(fresh: Bool) -> Bool {
        let defaults = UserDefaults.standard
        var gone = removed
        if !defaults.bool(forKey: "removedSavedSeeded") {
            // Before unsaving was recorded: what the Google import brought in and isn't saved now.
            gone.formUnion(Set(defaults.stringArray(forKey: "importedGoogleIDs") ?? []).subtracting(places.map(\.id)))
            defaults.set(true, forKey: "removedSavedSeeded")
        }
        let cloud = CloudSaved.read()
        gone.formUnion(cloud?.removed ?? [])
        let before = places.map(\.id)
        var mine = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let theirs = (cloud?.places ?? []).filter { !gone.contains($0.id) }
        for p in theirs {
            // This phone's copy has the photos and hours; lists and notes come from either.
            if var have = mine[p.id] {
                if have.lists == nil { have.lists = p.lists }
                if have.note == nil { have.note = p.note }
                mine[p.id] = have
            } else {
                mine[p.id] = p
            }
        }
        let cloudIDs = theirs.map(\.id), known = Set(cloudIDs), had = Set(before)
        let order = fresh ? cloudIDs + before.filter { !known.contains($0) }
                          : cloudIDs.filter { !had.contains($0) } + before
        let merged = order.filter { !gone.contains($0) }.compactMap { mine[$0] }
        let changed = merged != places
        places = merged
        removed = gone
        if changed { write() }
        if cloud == nil || Set(cloud!.places.map(\.id)) != Set(merged.map(\.id)) || Set(cloud!.removed) != gone { push() }
        NSLog("%@", "cloud: \(merged.count) saved, \(gone.count) removed, \(cloud?.places.count ?? -1) in cloud\(changed ? ", changed" : "")")
        return changed
    }

    private func push() {
        guard !PlacesAPI.isDemo else { return }
        let snapshot = places, gone = Array(removed)
        Self.disk.async { CloudSaved.write(.init(places: snapshot.map(CloudSaved.slim), removed: gone)) }
    }

    /// Adds places from the Google Maps import (Resources/Imported/google-saved.json, made by
    /// scripts/import_takeout.py) that haven't been added before. Each id is remembered, so a place
    /// you unsave stays unsaved, and re-running the import only brings in new ones.
    private func importFromGoogle() {
        // The import file is read only when it's new or has changed: it's a few megabytes, which
        // was tens of milliseconds at every launch.
        guard let url = Bundle.main.url(forResource: "google-saved", withExtension: "json") else { return }
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let stamp = "2-\(v?.fileSize ?? 0)-\(Int(v?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "importedGoogleFile") != stamp else { return }
        let bundled = Self.bundledImport()
        let key = "importedGoogleIDs"
        var seen = Set(defaults.stringArray(forKey: key) ?? [])
        let fresh = bundled.filter { !seen.contains($0.id) }
        let have = Set(places.map(\.id))
        places += fresh.filter { !have.contains($0.id) }
        seen.formUnion(fresh.map(\.id))
        // Photos saved before their ids were kept get them from the import (the same photo, by
        // name), so the copies already on disk go on being found once the place is looked up again.
        var ids: [String: String] = [:]
        for p in bundled { for photo in p.photos { if let id = photo.id { ids[photo.name] = id } } }
        var changed = !fresh.isEmpty
        for i in places.indices {
            for k in places[i].photos.indices where places[i].photos[k].id == nil {
                if let id = ids[places[i].photos[k].name] { places[i].photos[k].id = id; changed = true }
            }
        }
        defaults.set(Array(seen), forKey: key)
        defaults.set(stamp, forKey: "importedGoogleFile")
        if changed, let data = try? JSONEncoder().encode(places) { try? data.write(to: file, options: .atomic) }
    }

    private static func bundledImport() -> [Place] {
        guard let url = Bundle.main.url(forResource: "google-saved", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let g = row["google"] as? [String: Any], var p = Place(google: g) else { return nil }
            p.lists = row["lists"] as? [String]
            p.note = row["note"] as? String
            return p
        }
    }

    func contains(_ place: Place) -> Bool { places.contains { $0.id == place.id } }

    /// Returns true if the place is now saved.
    @discardableResult
    func toggle(_ place: Place) -> Bool {
        if let i = places.firstIndex(where: { $0.id == place.id }) {
            places.remove(at: i)
            removed.insert(place.id)
        } else {
            places.insert(place, at: 0)
            removed.remove(place.id)
        }
        save()
        push()
        return contains(place)
    }

    /// Keeps a saved copy current when fresher details come in. The lists and the note stay: they
    /// live only in the saved copy (a place opened from a search doesn't carry them).
    func refresh(_ place: Place) {
        guard let i = places.firstIndex(where: { $0.id == place.id }) else { return }
        var fresh = place
        if fresh.lists == nil { fresh.lists = places[i].lists }
        if fresh.note == nil { fresh.note = places[i].note }
        let old = places[i]
        guard fresh != old else { return }
        places[i] = fresh
        write()
        // Pins and rows hear about it only if something they show changed (not for new reviews or hours).
        if old.name != fresh.name || old.latitude != fresh.latitude || old.longitude != fresh.longitude || old.emoji != fresh.emoji
            || old.closedForGood != fresh.closedForGood || old.rating != fresh.rating || old.ratingCount != fresh.ratingCount
            || old.category != fresh.category || old.priceLevel != fresh.priceLevel || old.photos.isEmpty != fresh.photos.isEmpty {
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    private func save() {
        write()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Encoded and written off the main thread, in order (a few hundred places take tens of
    /// milliseconds to encode, which is several frames).
    private func write() {
        let snapshot = places, file = file
        Self.disk.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
        }
    }
    private static let disk = DispatchQueue(label: "favorites.disk", qos: .utility)
}

/// The saved places' copy in iCloud: the account's key-value store, which needs no sign-in screen,
/// syncs by itself, and is kept when the app is deleted. It holds 1 MB, so each place goes in
/// without its photos, hours and reviews (they come back when the place is next opened), and
/// compressed: a few hundred places are some tens of kilobytes.
enum CloudSaved {
    struct Copy: Codable {
        var places: [Place]
        var removed: [String]
    }
    /// iCloud has a newer list (from another phone, or on a new install once it arrives).
    static let changed = Notification.Name("CloudSavedChanged")
    private static let key = "saved.v1"

    #if targetEnvironment(simulator)
    // A simulator has no account: a local stand-in, so the merging can be tried there.
    private static let local = UserDefaults(suiteName: "cloud.stand-in")!
    private static func data() -> Data? { local.data(forKey: key) }
    private static func set(_ d: Data) { local.set(d, forKey: key) }
    #else
    private static let store: NSUbiquitousKeyValueStore = {
        let s = NSUbiquitousKeyValueStore.default
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: s, queue: .main) { _ in
            NotificationCenter.default.post(name: changed, object: nil)
        }
        s.synchronize()
        return s
    }()
    private static func data() -> Data? { store.data(forKey: key) }
    private static func set(_ d: Data) { store.set(d, forKey: key); store.synchronize() }
    #endif

    static func read() -> Copy? {
        guard let packed = data(), let raw = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
        return try? JSONDecoder().decode(Copy.self, from: raw)
    }

    static func write(_ copy: Copy) {
        guard let raw = try? JSONEncoder().encode(copy), let packed = try? (raw as NSData).compressed(using: .zlib) as Data else { return }
        // (The store takes 1 MB. Past that it would refuse, and what's there already would stay.)
        if packed.count > 900_000 { NSLog("%@", "cloud: too big, \(packed.count)") ; return }
        set(packed)
        NSLog("%@", "cloud: wrote \(copy.places.count) places, \(packed.count) bytes")
    }

    /// A place as it's kept in iCloud: what names it, places it and files it, without the bulk.
    static func slim(_ p: Place) -> Place {
        var s = p
        s.photos = []; s.reviews = []
        s.weekdayHours = nil; s.periods = nil; s.nextChange = nil; s.openNow = nil
        s.specialDays = nil; s.otherHours = nil
        s.summary = nil; s.aiSummary = nil; s.reviewSummary = nil; s.aiCredit = nil
        s.menuURL = nil; s.reserveURL = nil; s.linksChecked = nil
        return s
    }
}
