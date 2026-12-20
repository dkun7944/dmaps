import Foundation

/// Saved places, kept on this phone only (a JSON file in Application Support). Each favorite stores
/// the whole place, so the list and its pins show without any network calls.
final class Favorites {
    static let shared = Favorites()
    static let didChange = Notification.Name("FavoritesDidChange")

    private(set) var places: [Place] = []
    private let file: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("favorites.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Place].self, from: data) {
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
        let key = "importedGoogleIDs"
        var seen = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let fresh = Self.bundledImport().filter { !seen.contains($0.id) }
        guard !fresh.isEmpty else { return }
        let have = Set(places.map(\.id))
        places += fresh.filter { !have.contains($0.id) }
        seen.formUnion(fresh.map(\.id))
        UserDefaults.standard.set(Array(seen), forKey: key)
        if let data = try? JSONEncoder().encode(places) { try? data.write(to: file, options: .atomic) }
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

    /// Keeps a saved copy current when fresher details come in.
    func refresh(_ place: Place) {
        guard let i = places.firstIndex(where: { $0.id == place.id }) else { return }
        places[i] = place
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(places) { try? data.write(to: file, options: .atomic) }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
