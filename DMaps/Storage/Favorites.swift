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
        } else if PlacesAPI.isDemo {
            places = DemoPlaces.all.filter { ["demo-abraco", "demo-veselka"].contains($0.id) }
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
