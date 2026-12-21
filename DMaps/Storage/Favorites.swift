import Foundation

/// Saved places, kept on this phone only (a JSON file in Application Support). Each favorite stores
/// the whole place, so the list and its pins show without any network calls.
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
        } else {
            places.insert(place, at: 0)
        }
        save()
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
