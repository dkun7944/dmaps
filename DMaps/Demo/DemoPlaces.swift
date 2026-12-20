import MapKit
import UIKit

/// Invented East Village places, so the app runs (and screenshots) without a Google key.
/// Names, ratings and reviews are made up.
enum DemoPlaces {
    static let center = CLLocationCoordinate2D(latitude: 40.7268, longitude: -73.9840)

    static let all: [Place] = [
        make("demo-abraco", "Small Hours Coffee", "Coffee shop", "86 E 7th St", 40.7268, -73.9853, 4.7, 1240, 1, true, 18,
             tags: ["coffee", "cafe", "espresso", "food", "breakfast"]),
        make("demo-ninth", "Ninth Street Roasting", "Coffee shop", "341 E 10th St", 40.7277, -73.9808, 4.5, 860, 1, true, 19,
             tags: ["coffee", "cafe", "espresso"]),
        make("demo-veselka", "Kasha House", "Ukrainian restaurant", "144 2nd Ave", 40.7290, -73.9870, 4.5, 6120, 2, true, 24,
             tags: ["restaurant", "food", "dinner", "lunch", "breakfast"]),
        make("demo-noodle", "Low Tide Noodle", "Ramen restaurant", "103 1st Ave", 40.7262, -73.9855, 4.4, 2310, 2, true, 23,
             tags: ["restaurant", "food", "ramen", "dinner", "lunch"]),
        make("demo-taqueria", "Avenue A Taqueria", "Mexican restaurant", "120 Ave A", 40.7262, -73.9838, 4.3, 980, 1, false, 11,
             tags: ["restaurant", "food", "tacos", "lunch", "dinner"]),
        make("demo-pizza", "Tompkins Slice", "Pizza restaurant", "177 Ave A", 40.7285, -73.9826, 4.6, 3450, 1, true, 26,
             tags: ["restaurant", "food", "pizza", "lunch", "dinner"]),
        make("demo-wine", "Little Cellar", "Wine bar", "200 E 6th St", 40.7262, -73.9876, 4.6, 410, 3, false, 17,
             tags: ["bar", "wine", "drinks", "food"]),
        make("demo-bagel", "Second Avenue Bagel", "Bagel shop", "88 2nd Ave", 40.7272, -73.9887, 4.2, 1530, 1, true, 15,
             tags: ["food", "breakfast", "bagel", "cafe"]),
        make("demo-hardware", "Saint Mark's Hardware", "Hardware store", "28 St Marks Pl", 40.7287, -73.9880, 4.6, 290, nil, true, 19,
             tags: ["hardware store", "hardware", "tools", "keys"]),
        make("demo-supply", "East 4th Supply", "Hardware store", "103 E 4th St", 40.7255, -73.9876, 4.4, 155, nil, false, 9,
             tags: ["hardware store", "hardware", "tools", "paint"]),
    ]

    static func search(_ query: String, in region: MKCoordinateRegion) -> [Place] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        let words = q.split(separator: " ").map(String.init)
        return all.filter { p in
            let hay = ([p.name.lowercased(), p.category?.lowercased() ?? ""] + (tags[p.id] ?? [])).joined(separator: " ")
            return hay.contains(q) || words.allSatisfy { hay.contains($0) }
        }
    }

    static func details(_ place: Place) -> Place {
        var p = place
        p.phone = "(212) 555-01\(abs(place.id.hashValue) % 90 + 10)"
        p.website = URL(string: "https://example.com")
        p.summary = "A neighborhood spot with a short menu and a few seats by the window. Quiet before noon."
        p.weekdayHours = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"].enumerated().map {
            "\($0.element): \($0.offset >= 5 ? "9:00 AM" : "7:30 AM") – \($0.offset >= 4 ? "11:00 PM" : "9:00 PM")"
        }
        p.reviews = [
            Place.Review(author: "Sam R.", rating: 5, text: "Exactly what I want from a local place. Fast, friendly, and it never feels rushed.", when: "2 weeks ago"),
            Place.Review(author: "Jordan P.", rating: 4, text: "Good every time. It gets busy around lunch, so go early or late.", when: "a month ago"),
            Place.Review(author: "Alex M.", rating: 4, text: "Solid. Small space, but the staff make it work.", when: "3 months ago"),
        ]
        return p
    }

    /// Soft two-tone gradient, unique per photo, standing in for a real picture.
    static func photo(_ photo: Place.Photo) -> Data {
        let seed = abs(photo.name.hashValue)
        let hue = CGFloat(seed % 360) / 360
        let size = CGSize(width: 600, height: 450)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            let colors = [UIColor(hue: hue, saturation: 0.35, brightness: 0.75, alpha: 1).cgColor,
                          UIColor(hue: fmod(hue + 0.08, 1), saturation: 0.45, brightness: 0.45, alpha: 1).cgColor]
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            UIColor(white: 1, alpha: 0.12).setFill()
            UIBezierPath(ovalIn: CGRect(x: CGFloat(seed % 300), y: CGFloat(seed % 200), width: 260, height: 260)).fill()
        }
        return img.jpegData(compressionQuality: 0.8)!
    }

    private static var tags: [String: [String]] = [:]
    private static let types: [String: String] = [
        "demo-abraco": "coffee_shop", "demo-ninth": "coffee_shop", "demo-veselka": "ukrainian_restaurant",
        "demo-noodle": "ramen_restaurant", "demo-taqueria": "mexican_restaurant", "demo-pizza": "pizza_restaurant",
        "demo-wine": "wine_bar", "demo-bagel": "bagel_shop", "demo-hardware": "hardware_store", "demo-supply": "hardware_store",
    ]

    private static func make(_ id: String, _ name: String, _ category: String, _ address: String,
                             _ lat: Double, _ lng: Double, _ rating: Double, _ count: Int, _ price: Int?,
                             _ open: Bool, _ changeHour: Int, tags t: [String]) -> Place {
        tags[id] = t
        var next = Calendar.current.date(bySettingHour: changeHour % 24, minute: 0, second: 0, of: Date())!
        if next < Date() { next = Calendar.current.date(byAdding: .day, value: 1, to: next)! }
        return Place(id: id, name: name, category: category, address: "\(address), New York, NY 10009", shortAddress: address,
                     latitude: lat, longitude: lng, rating: rating, ratingCount: count, priceLevel: price,
                     openNow: open, weekdayHours: nil, nextChange: next, phone: nil, website: nil, googleMapsURL: nil,
                     summary: nil, photos: (0..<5).map { Place.Photo(name: "demo:\(id)/\($0)", width: 600, height: 450, author: nil) },
                     reviews: [], primaryType: Self.types[id])
    }
}
