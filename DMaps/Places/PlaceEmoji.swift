import CoreText
import Foundation
import UIKit

/// One emoji per place, as specific as the data allows. Signals, most specific first:
///   1. Google's primary type, if it's specific ("izakaya_restaurant" → 🏮, not just "restaurant")
///   2. Google's other types for the place (many are "restaurant" first, "pizza_restaurant" second)
///   3. Words in the name ("Joe's Pizza" → 🍕, "La Taqueria" → 🌮, "… Omakase" → 🍣)
///   4. What it serves (coffee, cocktails, wine, beer, dessert…), for places that are only "restaurant"/"bar"
///   5. The type's last word ("…_store" → 🛍️), then the display category, then 📍
/// Cuisines without a food emoji of their own get their flag, so 🍛 and 🍜 don't stand in for everything.
extension Place {
    var emoji: String {
        let all = ([primaryType] + (types ?? []).map(Optional.some)).compactMap { $0 }
        // 1–2: the first specific type we know.
        for t in all where !Self.generic.contains(t) {
            if let e = Self.exact[t] { return e }
        }
        // 3: the name. Whole-word-ish match on lowercased name.
        let n = " " + name.lowercased().folding(options: .diacriticInsensitive, locale: nil) + " "
        for (word, e) in Self.nameWords where n.contains(word) { return e }
        // A bar that says no more than "bar": by what it charges and pours.
        if all.contains("bar") || n.contains(" bar") { return barEmoji }
        // 4: what it serves, for generic restaurants.
        if let s = serves {
            for (key, e) in Self.servesOrder where s.contains(key) { return e }
        }
        // 5: broad fallbacks.
        for t in all {
            if let e = Self.exact[t] { return e }
            for (suffix, e) in Self.suffixes where t.hasSuffix(suffix) { return e }
        }
        let c = (category ?? "").lowercased()
        for (word, e) in Self.nameWords where (" " + c + " ").contains(word) { return e }
        return "📍"
    }

    /// For a plain bar: a beer for the cheap ones (dives), a cocktail for the dear ones; in between,
    /// or with no price known, by what it pours.
    private var barEmoji: String {
        if let p = priceLevel, p > 0 {
            if p <= 1 { return "🍺" }
            if p >= 3 { return "🍸" }
        }
        let s = Set(serves ?? [])
        if s.contains("cocktails") { return "🍸" }
        if s.contains("beer") { return "🍺" }
        if s.contains("wine") { return "🍷" }
        return "🍸"
    }

    /// Types too broad to say anything on their own.
    private static let generic: Set<String> = [
        "restaurant", "food", "bar", "point_of_interest", "establishment", "store", "food_store",
        "meal_takeaway", "meal_delivery", "service", "tourist_attraction",
    ]

    private static let exact: [String: String] = [
        // Coffee and tea
        "coffee_shop": "☕️", "cafe": "☕️", "coffee_roastery": "☕️", "coffee_stand": "☕️", "espresso_bar": "☕️",
        "tea_house": "🍵", "tea_store": "🍵", "bubble_tea_store": "🧋", "juice_shop": "🧃", "smoothie_shop": "🥤",
        "acai_shop": "🫐", "cat_cafe": "🐈", "dog_cafe": "🐕", "internet_cafe": "💻",
        // Bakeries and sweets
        "bakery": "🥐", "pastry_shop": "🥐", "bagel_shop": "🥯", "donut_shop": "🍩", "cake_shop": "🎂",
        "cupcake_shop": "🧁", "cookie_shop": "🍪", "pie_shop": "🥧", "dessert_shop": "🍰", "dessert_restaurant": "🍰",
        "ice_cream_shop": "🍦", "gelato_shop": "🍨", "frozen_yogurt_shop": "🍨", "candy_store": "🍬",
        "confectionery": "🍬", "chocolate_shop": "🍫", "chocolate_factory": "🍫", "waffle_shop": "🧇",
        "pancake_restaurant": "🥞", "creperie": "🥞", "pretzel_shop": "🥨",
        // Breakfast, sandwiches, quick food
        "breakfast_restaurant": "🍳", "diner": "🍳", "brunch_restaurant": "🥞", "sandwich_shop": "🥪", "deli": "🥪",
        "hamburger_restaurant": "🍔", "american_restaurant": "🍔", "fast_food_restaurant": "🍟",
        "hot_dog_restaurant": "🌭", "hot_dog_stand": "🌭", "salad_shop": "🥗", "soup_restaurant": "🍲",
        "food_court": "🥘", "cafeteria": "🥘", "food_truck": "🚚", "snack_bar": "🍿", "buffet_restaurant": "🥘",
        "fine_dining_restaurant": "🥂", "family_restaurant": "🥘", "bar_and_grill": "🍔", "gastropub": "🍻",
        // Meat, chicken, seafood
        "barbecue_restaurant": "🍖", "steak_house": "🥩", "chicken_restaurant": "🍗", "fried_chicken_restaurant": "🍗",
        "chicken_wings_restaurant": "🍗", "soul_food_restaurant": "🍗", "southern_restaurant": "🍗",
        "seafood_restaurant": "🦐", "oyster_bar_restaurant": "🦪", "lobster_restaurant": "🦞", "crab_house": "🦀",
        "fish_and_chips_restaurant": "🐟", "cajun_restaurant": "🦐", "creole_restaurant": "🦐",
        // Plant-based
        "vegan_restaurant": "🌱", "vegetarian_restaurant": "🥦", "health_food_restaurant": "🥗",
        // East Asian
        "japanese_restaurant": "🍱", "sushi_restaurant": "🍣", "ramen_restaurant": "🍜", "izakaya_restaurant": "🏮",
        "yakitori_restaurant": "🍢", "yakiniku_restaurant": "🥓", "tempura_restaurant": "🍤", "udon_noodle_restaurant": "🍜",
        "soba_noodle_restaurant": "🍜", "tonkatsu_restaurant": "🍱", "japanese_curry_restaurant": "🍛",
        "okonomiyaki_restaurant": "🥞", "teppanyaki_restaurant": "🔥", "kaiseki_restaurant": "🍱",
        "chinese_restaurant": "🥡", "cantonese_restaurant": "🥡", "dim_sum_restaurant": "🥟", "dumpling_restaurant": "🥟",
        "sichuan_restaurant": "🌶️", "hunan_restaurant": "🌶️", "chinese_noodle_restaurant": "🍜", "noodle_shop": "🍜",
        "hot_pot_restaurant": "🍲", "taiwanese_restaurant": "🇹🇼", "peking_duck_restaurant": "🦆",
        "korean_restaurant": "🇰🇷", "korean_barbecue_restaurant": "🥓", "mongolian_barbecue_restaurant": "🍖",
        // Southeast and South Asian
        "thai_restaurant": "🇹🇭", "vietnamese_restaurant": "🇻🇳", "pho_restaurant": "🍜", "filipino_restaurant": "🇵🇭",
        "indonesian_restaurant": "🇮🇩", "malaysian_restaurant": "🇲🇾", "singaporean_restaurant": "🇸🇬",
        "burmese_restaurant": "🇲🇲", "cambodian_restaurant": "🇰🇭", "laotian_restaurant": "🇱🇦",
        "indian_restaurant": "🍛", "south_indian_restaurant": "🍛", "north_indian_restaurant": "🍛",
        "pakistani_restaurant": "🇵🇰", "bangladeshi_restaurant": "🇧🇩", "nepalese_restaurant": "🇳🇵",
        "sri_lankan_restaurant": "🇱🇰", "tibetan_restaurant": "🥟", "himalayan_restaurant": "🥟", "asian_restaurant": "🥢",
        "asian_fusion_restaurant": "🥢", "pan_asian_restaurant": "🥢", "poke_restaurant": "🍣", "hawaiian_restaurant": "🌺",
        // Middle East and Africa
        "middle_eastern_restaurant": "🧆", "falafel_restaurant": "🧆", "lebanese_restaurant": "🇱🇧",
        "israeli_restaurant": "🇮🇱", "turkish_restaurant": "🇹🇷", "kebab_shop": "🥙", "shawarma_restaurant": "🥙",
        "gyro_restaurant": "🥙", "persian_restaurant": "🇮🇷", "afghani_restaurant": "🇦🇫", "yemeni_restaurant": "🇾🇪",
        "moroccan_restaurant": "🇲🇦", "egyptian_restaurant": "🇪🇬", "ethiopian_restaurant": "🇪🇹",
        "eritrean_restaurant": "🇪🇷", "west_african_restaurant": "🌍", "african_restaurant": "🌍",
        "nigerian_restaurant": "🇳🇬", "senegalese_restaurant": "🇸🇳",
        // Europe
        "italian_restaurant": "🍝", "pizza_restaurant": "🍕", "pasta_restaurant": "🍝", "trattoria": "🍝",
        "french_restaurant": "🥖", "bistro": "🥖", "brasserie": "🥖", "spanish_restaurant": "🥘",
        "tapas_restaurant": "🫒", "basque_restaurant": "🫒", "portuguese_restaurant": "🇵🇹", "greek_restaurant": "🇬🇷",
        "mediterranean_restaurant": "🫒", "german_restaurant": "🥨", "austrian_restaurant": "🇦🇹",
        "british_restaurant": "🇬🇧", "irish_restaurant": "🇮🇪", "scandinavian_restaurant": "🐟",
        "polish_restaurant": "🥟", "ukrainian_restaurant": "🥟", "russian_restaurant": "🇷🇺",
        "georgian_restaurant": "🇬🇪", "hungarian_restaurant": "🇭🇺", "eastern_european_restaurant": "🥟",
        "swiss_restaurant": "🧀", "fondue_restaurant": "🫕", "belgian_restaurant": "🧇", "european_restaurant": "🥘",
        // The Americas
        "mexican_restaurant": "🌮", "taco_restaurant": "🌮", "taqueria": "🌮", "burrito_restaurant": "🌯",
        "tex_mex_restaurant": "🌯", "latin_american_restaurant": "🫓", "salvadoran_restaurant": "🫓",
        "venezuelan_restaurant": "🫓", "colombian_restaurant": "🇨🇴", "peruvian_restaurant": "🇵🇪",
        "brazilian_restaurant": "🇧🇷", "argentinian_restaurant": "🇦🇷", "chilean_restaurant": "🇨🇱",
        "cuban_restaurant": "🇨🇺", "puerto_rican_restaurant": "🇵🇷", "dominican_restaurant": "🇩🇴",
        "caribbean_restaurant": "🌴", "jamaican_restaurant": "🇯🇲", "haitian_restaurant": "🇭🇹",
        "empanada_restaurant": "🥟", "churrascaria": "🥩", "new_american_restaurant": "🥘", "californian_restaurant": "🥑",
        // Drinks
        "bar": "🍸", "cocktail_bar": "🍸", "wine_bar": "🍷", "pub": "🍻", "irish_pub": "🍻", "beer_hall": "🍺",
        "beer_garden": "🍺", "brewery": "🍺", "brewpub": "🍺", "sports_bar": "📺", "dive_bar": "🍺",
        "sake_bar": "🍶", "whiskey_bar": "🥃", "speakeasy": "🥃", "tiki_bar": "🍹", "champagne_bar": "🍾",
        "rooftop_bar": "🌇", "hotel_bar": "🍸", "lounge_bar": "🛋️", "hookah_bar": "💨", "cidery": "🍏",
        "winery": "🍇", "distillery": "🥃", "mezcaleria": "🌵", "karaoke": "🎤", "night_club": "🪩",
        "liquor_store": "🍾", "wine_store": "🍷", "beer_store": "🍺",
        // Food shopping
        "grocery_store": "🛒", "supermarket": "🛒", "asian_grocery_store": "🛒", "convenience_store": "🏪",
        "market": "🧺", "farmers_market": "🥕", "butcher_shop": "🥩", "fish_market": "🐟", "cheese_shop": "🧀",
        "spice_store": "🌶️", "health_food_store": "🥦", "specialty_food_store": "🫙",
        // Shopping
        "hardware_store": "🔨", "home_improvement_store": "🔨", "book_store": "📚", "clothing_store": "👕",
        "shoe_store": "👟", "jewelry_store": "💍", "electronics_store": "🔌", "cell_phone_store": "📱",
        "furniture_store": "🛋️", "home_goods_store": "🏠", "gift_shop": "🎁", "florist": "💐", "garden_center": "🪴",
        "pet_store": "🐾", "sporting_goods_store": "⚽️", "bicycle_store": "🚲", "toy_store": "🧸", "drugstore": "💊",
        "pharmacy": "💊", "cosmetics_store": "💄", "beauty_salon": "💅", "hair_salon": "💇", "barber_shop": "💈",
        "nail_salon": "💅", "spa": "🧖", "tattoo_shop": "🪡", "optician": "👓", "thrift_store": "🧥",
        "vintage_store": "🧥", "record_store": "💿", "music_store": "🎸", "art_supply_store": "🎨",
        "stationery_store": "✏️", "camera_store": "📷", "department_store": "🏬", "shopping_mall": "🏬",
        "laundry": "🧺", "dry_cleaner": "🧺", "tailor": "🪡", "locksmith": "🔑", "bank": "🏦", "atm": "🏧",
        "post_office": "📮", "shipping_service": "📦",
        // Culture, outdoors, health, travel
        "museum": "🏛️", "art_gallery": "🖼️", "art_museum": "🖼️", "history_museum": "🏛️", "library": "📖",
        "movie_theater": "🎬", "performing_arts_theater": "🎭", "opera_house": "🎭", "theater": "🎭",
        "live_music_venue": "🎸", "concert_hall": "🎼", "comedy_club": "🎭", "jazz_club": "🎷",
        "park": "🌳", "dog_park": "🐕", "playground": "🛝", "garden": "🌷", "botanical_garden": "🌷",
        "national_park": "🏞️", "state_park": "🏞️", "hiking_area": "🥾", "beach": "🏖️", "marina": "⛵️",
        "zoo": "🦁", "aquarium": "🐠", "amusement_park": "🎢", "bowling_alley": "🎳",
        "historical_landmark": "🗽", "monument": "🗽", "church": "⛪️", "place_of_worship": "🛐", "synagogue": "🕍",
        "mosque": "🕌", "hindu_temple": "🛕", "buddhist_temple": "🛕", "cemetery": "🪦",
        "gym": "🏋️", "fitness_center": "🏋️", "yoga_studio": "🧘", "swimming_pool": "🏊", "sports_club": "🏅",
        "climbing_gym": "🧗", "golf_course": "⛳️", "ski_resort": "⛷️", "stadium": "🏟️", "arena": "🏟️",
        "hospital": "🏥", "doctor": "🩺", "dentist": "🦷", "dental_clinic": "🦷", "veterinary_care": "🐾",
        "hotel": "🏨", "motel": "🏨", "hostel": "🛏️", "bed_and_breakfast": "🛏️", "lodging": "🏨", "resort_hotel": "🏝️",
        "airport": "✈️", "train_station": "🚆", "subway_station": "🚇", "bus_station": "🚌", "transit_station": "🚉",
        "ferry_terminal": "⛴️", "parking": "🅿️", "gas_station": "⛽️", "car_rental": "🚗", "car_repair": "🔧",
        "school": "🏫", "university": "🎓", "primary_school": "🏫", "coworking_space": "💻", "corporate_office": "🏢",
        "city_hall": "🏛️", "courthouse": "⚖️", "embassy": "🏳️", "police": "🚓", "fire_station": "🚒",
        "apartment_building": "🏠", "housing_complex": "🏠", "neighborhood": "🏘️", "locality": "🏙️", "city": "🏙️",
    ]

    /// Name words, checked in order (more specific first). Spaces around words avoid matches inside
    /// other words ("bar" in "barber").
    static let nameWords: [(String, String)] = [
        (" omakase", "🍣"), ("sushi", "🍣"), ("ramen", "🍜"), (" pho ", "🍜"), (" pho", "🍜"), ("udon", "🍜"),
        ("soba", "🍜"), ("noodle", "🍜"), ("izakaya", "🏮"), ("yakitori", "🍢"), ("tempura", "🍤"),
        ("dumpling", "🥟"), ("dim sum", "🥟"), (" bao", "🥟"), ("pierogi", "🥟"), ("momo", "🥟"), ("empanada", "🥟"),
        ("hot pot", "🍲"), ("hotpot", "🍲"), (" bbq", "🍖"), ("barbecue", "🍖"), ("smokehouse", "🍖"),
        ("steakhouse", "🥩"), (" steak", "🥩"), ("churrasc", "🥩"), (" oyster", "🦪"), ("lobster", "🦞"),
        (" crab", "🦀"), ("seafood", "🦐"), (" fish ", "🐟"), ("poke", "🍣"), ("wings", "🍗"), ("chicken", "🍗"),
        ("burger", "🍔"), ("hot dog", "🌭"), (" fries", "🍟"), ("pizz", "🍕"), (" slice", "🍕"), ("pasta", "🍝"),
        ("trattoria", "🍝"), ("osteria", "🍝"), ("taqueria", "🌮"), ("taco", "🌮"), ("burrito", "🌯"),
        ("tamal", "🫔"), ("arepa", "🫓"), ("pupus", "🫓"), ("falafel", "🧆"), ("shawarma", "🥙"), ("kebab", "🥙"),
        (" gyro", "🥙"), ("halal", "🥙"), ("mezze", "🧆"), ("tapas", "🫒"), ("dosa", "🍛"), ("biryani", "🍛"), ("banh mi", "🥖"), ("ceviche", "🐟"), ("pupuser", "🫓"), ("pierog", "🥟"), ("bodega", "🏪"), ("curry", "🍛"), ("masala", "🍛"), ("tandoor", "🍛"), (" thai", "🇹🇭"),
        ("bagel", "🥯"), ("donut", "🍩"), ("doughnut", "🍩"), ("croissant", "🥐"), ("boulangerie", "🥐"),
        ("patisserie", "🥐"), ("bakery", "🥐"), ("bakeshop", "🥐"), ("cupcake", "🧁"), ("cookie", "🍪"),
        (" pie ", "🥧"), (" pies", "🥧"), ("cake", "🍰"), ("gelat", "🍨"), ("ice cream", "🍦"), ("creamery", "🍦"),
        ("froyo", "🍨"), ("chocolat", "🍫"), ("candy", "🍬"), ("waffle", "🧇"), ("pancake", "🥞"), ("crepe", "🥞"),
        ("creperie", "🥞"), ("pretzel", "🥨"), ("cheese", "🧀"), ("fondue", "🫕"), ("salad", "🥗"), (" soup", "🍲"),
        ("vegan", "🌱"), ("bubble tea", "🧋"), ("boba", "🧋"), (" tea ", "🍵"), ("matcha", "🍵"), ("juice", "🧃"),
        ("smoothie", "🥤"), ("espresso", "☕️"), ("coffee", "☕️"), ("roaster", "☕️"), (" cafe", "☕️"),
        (" café", "☕️"), ("deli ", "🥪"), (" deli", "🥪"), ("sandwich", "🥪"), ("hero", "🥪"), (" diner", "🍳"),
        ("brunch", "🥞"), ("breakfast", "🍳"), ("bistro", "🥖"), ("brasserie", "🥖"), ("boulang", "🥖"),
        ("brewery", "🍺"), ("brewing", "🍺"), ("taproom", "🍺"), ("beer", "🍺"), (" pub", "🍻"), ("tavern", "🍻"),
        ("saloon", "🍻"), ("wine", "🍷"), ("vino", "🍷"), (" sake", "🍶"), ("whisk", "🥃"), ("mezcal", "🌵"),
        ("tiki", "🍹"), ("cocktail", "🍸"), ("lounge", "🍸"), (" dive", "🍺"), ("alehouse", "🍺"), ("ale house", "🍺"),
        ("billiard", "🎱"), ("karaoke", "🎤"),
        ("market", "🧺"), ("grocer", "🛒"), ("hardware", "🔨"), ("books", "📚"), ("records", "💿"),
        // A cuisine named outright.
        ("ristorante", "🍝"), ("cucina", "🍝"), ("italian", "🍝"), (" tavola", "🍝"), ("mexican", "🌮"), ("cantina", "🌮"),
        ("chinese", "🥡"), (" wok", "🥡"), ("szechuan", "🌶️"), ("sichuan", "🌶️"), ("hunan", "🌶️"), ("japanese", "🍱"),
        ("korean", "🇰🇷"), ("vietnam", "🇻🇳"), ("indian", "🍛"), ("french", "🥖"), ("greek", "🇬🇷"), ("turkish", "🇹🇷"),
        ("ethiopian", "🇪🇹"), ("peruvian", "🇵🇪"), ("cuban", "🇨🇺"), ("caribbean", "🏝️"), ("jamaican", "🇯🇲"),
        ("spanish", "🫒"), ("mediterranean", "🫒"), ("ukrainian", "🇺🇦"), ("polish", "🇵🇱"), ("filipino", "🇵🇭"),
        // Nothing more to go on: a dish of food. (A plate with a knife and fork said "restaurant" and nothing else.)
        ("restaurant", "🥘"), ("kitchen", "🥘"), ("eatery", "🥘"), (" grill", "🍔"),
    ]

    /// Emoji that only say what kind of place it is, not what it's like: anything more telling beats them.
    static let vague: Set<String> = ["🥘", "📍", "🛍️", "🍸", "⭐️"]

    /// Google's "serves…" flags, in the order they say the most about a generic place.
    private static let servesOrder: [(String, String)] = [
        ("coffee", "☕️"), ("cocktails", "🍸"), ("wine", "🍷"), ("beer", "🍺"), ("dessert", "🍰"),
        ("breakfast", "🍳"), ("brunch", "🥞"), ("vegetarian", "🥦"), ("dinner", "🥘"), ("lunch", "🥘"),
    ]

    private static let suffixes: [(String, String)] = [
        ("_restaurant", "🥘"), ("_bar", "🍸"), ("_store", "🛍️"), ("_shop", "🛍️"), ("_museum", "🏛️"),
        ("_park", "🌳"), ("_hotel", "🏨"), ("_station", "🚉"), ("_school", "🏫"), ("_clinic", "🩺"),
    ]
}


/// The emoji font. The iOS 26.3 simulator looks for it in Fonts/Core but ships it in Fonts/CoreAddition,
/// so every emoji draws as a "?" box; in the simulator, build the font straight from the real file.
/// Devices use the system font as normal.
enum EmojiFont {
    private static let simulatorFont: UIFont? = {
        #if targetEnvironment(simulator)
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        let url = URL(fileURLWithPath: root + "/System/Library/Fonts/CoreAddition/AppleColorEmoji-160px.ttc")
        if let d = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first {
            return CTFontCreateWithFontDescriptor(d, 17, nil) as UIFont
        }
        #endif
        return nil
    }()

    static func of(size: CGFloat) -> UIFont { simulatorFont?.withSize(size) ?? .systemFont(ofSize: size) }

    /// How far an emoji's visible pixels sit from the middle of its text box, in points. Emoji glyphs
    /// carry the font's line spacing and side bearings, so many draw low or off to one side when
    /// centered as text. Each one is measured once: drawn off-screen at 4x, its inked pixels found,
    /// and the gap between their center and the box's center kept in an index. Subtract it to center.
    static func inkOffset(_ emoji: String, size: CGFloat) -> CGPoint {
        let key = "\(emoji)|\(size)"
        if let o = inkIndex[key] { return o }
        let scale: CGFloat = 4
        let s = NSAttributedString(string: emoji, attributes: [.font: of(size: size)])
        let b = s.size()
        let w = Int(ceil(b.width * scale)), h = Int(ceil(b.height * scale))
        var offset = CGPoint.zero
        if w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: scale, y: -scale)
            UIGraphicsPushContext(ctx)
            s.draw(at: .zero)
            UIGraphicsPopContext()
            if let data = ctx.data?.assumingMemoryBound(to: UInt8.self) {
                var minX = w, maxX = -1, minY = h, maxY = -1
                for y in 0..<h {
                    let row = data + y * w * 4
                    for x in 0..<w where row[x * 4 + 3] > 24 {
                        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
                if maxX >= 0 {
                    // Bitmap rows run top-down here, the same way as the text box.
                    let inkCenter = CGPoint(x: CGFloat(minX + maxX + 1) / 2 / scale, y: CGFloat(minY + maxY + 1) / 2 / scale)
                    offset = CGPoint(x: inkCenter.x - b.width / 2, y: inkCenter.y - b.height / 2)
                }
            }
        }
        inkIndex[key] = offset
        return offset
    }

    nonisolated(unsafe) private static var inkIndex: [String: CGPoint] = [:]
}
