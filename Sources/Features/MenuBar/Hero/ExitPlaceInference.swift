import Foundation
import Mihomo

/// A geographic coordinate in degrees (longitude east of Greenwich, latitude north of equator).
public struct GeoCoordinate: Equatable, Hashable, Sendable {
    public let longitude: Double
    public let latitude: Double

    public init(longitude: Double, latitude: Double) {
        self.longitude = longitude
        self.latitude = latitude
    }

    /// The same longitude normalized into `−180..<180` for Pacific-unwrapped map lookups.
    public var wrappedLongitude: Double {
        let remainder = longitude.truncatingRemainder(dividingBy: 360)
        if remainder >= 180 { return remainder - 360 }
        if remainder < -180 { return remainder + 360 }
        return remainder
    }
}

/// An inferred exit place derived from a proxy node name or `DIRECT`.
public struct ExitPlace: Equatable, Hashable, Sendable {
    public let displayName: String
    public let regionCode: String?
    public let coordinate: GeoCoordinate?
    public let isDirect: Bool
    public let isInferred: Bool

    public init(
        displayName: String,
        regionCode: String?,
        coordinate: GeoCoordinate?,
        isDirect: Bool,
        isInferred: Bool
    ) {
        self.displayName = displayName
        self.regionCode = regionCode
        self.coordinate = coordinate
        self.isDirect = isDirect
        self.isInferred = isInferred
    }
}

/// Pure, offline inference mapping proxy node names (flags, Chinese/English city & region names,
/// IATA/ISO tokens, and `DIRECT`) to localized exit places and approximate coordinates.
public enum ExitPlaceInference {
    private struct PlaceEntry {
        let tokens: [String]
        let regionCode: String
        let englishName: String
        let chineseName: String
        let coordinate: GeoCoordinate
    }

    private struct CacheKey: Hashable {
        let nodeName: String
        let languageIdentifier: String
    }

    private static let cacheLimit = 1_024
    private static var inferenceCache: [CacheKey: ExitPlace] = [:]

    /// Resolves a node name (e.g. `"🇭🇰 香港 01"`, `"Tokyo-02"`, `"SG-IPLC"`, `"US West"`, `"DIRECT"`)
    /// to an `ExitPlace`. Unknown names fall back verbatim with `isInferred == false`.
    public static func infer(from nodeName: String, locale: Locale = defaultLocale) -> ExitPlace {
        let key = CacheKey(nodeName: nodeName, languageIdentifier: locale.identifier)
        if let cached = inferenceCache[key] {
            return cached
        }
        let resolved = computeInference(from: nodeName, locale: locale)
        if inferenceCache.count >= cacheLimit {
            inferenceCache.removeAll(keepingCapacity: true)
        }
        inferenceCache[key] = resolved
        return resolved
    }

    private static func computeInference(from nodeName: String, locale: Locale) -> ExitPlace {
        let trimmed = nodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == ExitTraffic.direct {
            return ExitPlace(
                displayName: ProxyName.string(ExitTraffic.direct),
                regionCode: nil,
                coordinate: nil,
                isDirect: true,
                isInferred: false
            )
        }

        let isChinese = locale.language.languageCode == .chinese

        // 1. Sub-regions and cities first (more specific than country flags or country names).
        if let city = matchEntry(in: trimmed, from: cityEntries) {
            return ExitPlace(
                displayName: isChinese ? city.chineseName : city.englishName,
                regionCode: city.regionCode,
                coordinate: city.coordinate,
                isDirect: false,
                isInferred: true
            )
        }

        // 2. Flag emoji (e.g. 🇭🇰 -> HK).
        if let flagCode = flagRegionCode(in: trimmed), let region = regionPlace(code: flagCode, locale: locale) {
            return region
        }

        // 3. Known region tokens and localized country names.
        if let region = matchEntry(in: trimmed, from: regionEntries) {
            return ExitPlace(
                displayName: isChinese ? region.chineseName : region.englishName,
                regionCode: region.regionCode,
                coordinate: region.coordinate,
                isDirect: false,
                isInferred: true
            )
        }

        if let isoCode = matchISORegionCode(in: trimmed), let region = regionPlace(code: isoCode, locale: locale) {
            return region
        }

        return ExitPlace(
            displayName: nodeName,
            regionCode: nil,
            coordinate: nil,
            isDirect: false,
            isInferred: false
        )
    }

    /// Approximate coordinate for the local Mac from its current time zone (zero network).
    public static func approximateHomeCoordinate(timeZone: TimeZone = .current) -> GeoCoordinate {
        if let known = timeZoneCoordinates[timeZone.identifier] {
            return known
        }
        let lon = Double(timeZone.secondsFromGMT()) / 240.0
        return GeoCoordinate(longitude: min(max(lon, -180), 180), latitude: 35.0)
    }

    public static var defaultLocale: Locale {
        Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en")
    }

    private static func regionPlace(code: String, locale: Locale) -> ExitPlace? {
        let upper = code.uppercased()
        let isChinese = locale.language.languageCode == .chinese
        if let override = regionEntries.first(where: { $0.regionCode == upper }) {
            return ExitPlace(
                displayName: isChinese ? override.chineseName : override.englishName,
                regionCode: upper,
                coordinate: override.coordinate,
                isDirect: false,
                isInferred: true
            )
        }
        guard let coordinate = extraCountryCoordinates[upper] else { return nil }
        let displayName = locale.localizedString(forRegionCode: upper) ?? upper
        return ExitPlace(
            displayName: displayName,
            regionCode: upper,
            coordinate: coordinate,
            isDirect: false,
            isInferred: true
        )
    }

    private static func matchEntry(in text: String, from entries: [PlaceEntry]) -> PlaceEntry? {
        var best: (length: Int, entry: PlaceEntry)?
        for entry in entries {
            for token in entry.tokens {
                guard token.count > (best?.length ?? 0), containsToken(token, in: text) else { continue }
                best = (token.count, entry)
            }
        }
        return best?.entry
    }

    private static func flagRegionCode(in text: String) -> String? {
        var code = ""
        for scalar in text.unicodeScalars where (0x1F1E6...0x1F1FF).contains(scalar.value) {
            guard let letter = UnicodeScalar(0x41 + scalar.value - 0x1F1E6) else { return nil }
            code.unicodeScalars.append(letter)
            if code.count == 2 { return code }
        }
        return nil
    }

    private static func matchISORegionCode(in text: String) -> String? {
        var best: (length: Int, code: String)?
        for item in localizedISORegions {
            guard item.name.count > (best?.length ?? 0),
                extraCountryCoordinates[item.code] != nil || regionByCode[item.code] != nil,
                containsToken(item.name, in: text)
            else { continue }
            best = (item.name.count, item.code)
        }
        return best?.code
    }

    private static func containsToken(_ token: String, in text: String) -> Bool {
        guard !token.isEmpty else { return false }
        let isASCII = token.unicodeScalars.allSatisfy(\.isASCII)
        var start = text.startIndex
        while let range = text.range(of: token, options: .caseInsensitive, range: start..<text.endIndex) {
            if !isASCII { return true }
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            if before?.isLetter != true, after?.isLetter != true { return true }
            start = text.index(after: range.lowerBound)
        }
        return false
    }

    private static let localizedISORegions: [(name: String, code: String)] = {
        var names: [(name: String, code: String)] = []
        for identifier in ["zh-Hans", "en"] {
            let locale = Locale(identifier: identifier)
            for region in Locale.Region.isoRegions {
                guard let name = locale.localizedString(forRegionCode: region.identifier) else { continue }
                names.append((name, region.identifier))
            }
        }
        return names
    }()

    private static let cityEntries: [PlaceEntry] = [
        PlaceEntry(
            tokens: ["Hong Kong", "HongKong", "香港", "HKG"],
            regionCode: "HK",
            englishName: "Hong Kong",
            chineseName: "香港",
            coordinate: GeoCoordinate(longitude: 114.17, latitude: 22.32)
        ),
        PlaceEntry(
            tokens: ["Tokyo", "东京", "東京", "NRT", "HND", "TYO"],
            regionCode: "JP",
            englishName: "Tokyo",
            chineseName: "东京",
            coordinate: GeoCoordinate(longitude: 139.69, latitude: 35.69)
        ),
        PlaceEntry(
            tokens: ["Osaka", "大阪", "KIX", "OSA"],
            regionCode: "JP",
            englishName: "Osaka",
            chineseName: "大阪",
            coordinate: GeoCoordinate(longitude: 135.50, latitude: 34.69)
        ),
        PlaceEntry(
            tokens: ["Singapore", "新加坡", "狮城", "SIN"],
            regionCode: "SG",
            englishName: "Singapore",
            chineseName: "新加坡",
            coordinate: GeoCoordinate(longitude: 103.82, latitude: 1.35)
        ),
        PlaceEntry(
            tokens: ["Taipei", "台北", "臺北", "TPE"],
            regionCode: "TW",
            englishName: "Taipei",
            chineseName: "台北",
            coordinate: GeoCoordinate(longitude: 121.56, latitude: 25.03)
        ),
        PlaceEntry(
            tokens: ["Kaohsiung", "高雄", "KHH"],
            regionCode: "TW",
            englishName: "Kaohsiung",
            chineseName: "高雄",
            coordinate: GeoCoordinate(longitude: 120.30, latitude: 22.62)
        ),
        PlaceEntry(
            tokens: ["Seoul", "首尔", "首爾", "ICN", "SEL"],
            regionCode: "KR",
            englishName: "Seoul",
            chineseName: "首尔",
            coordinate: GeoCoordinate(longitude: 126.98, latitude: 37.57)
        ),
        PlaceEntry(
            tokens: ["Los Angeles", "洛杉矶", "洛杉磯", "LAX"],
            regionCode: "US",
            englishName: "Los Angeles",
            chineseName: "洛杉矶",
            coordinate: GeoCoordinate(longitude: -118.24, latitude: 34.05)
        ),
        PlaceEntry(
            tokens: ["San Jose", "圣何塞", "聖荷西", "SJC"],
            regionCode: "US",
            englishName: "San Jose",
            chineseName: "圣何塞",
            coordinate: GeoCoordinate(longitude: -121.89, latitude: 37.34)
        ),
        PlaceEntry(
            tokens: ["San Francisco", "旧金山", "三藩市", "SFO"],
            regionCode: "US",
            englishName: "San Francisco",
            chineseName: "旧金山",
            coordinate: GeoCoordinate(longitude: -122.42, latitude: 37.77)
        ),
        PlaceEntry(
            tokens: ["Seattle", "西雅图", "西雅圖", "SEA"],
            regionCode: "US",
            englishName: "Seattle",
            chineseName: "西雅图",
            coordinate: GeoCoordinate(longitude: -122.33, latitude: 47.61)
        ),
        PlaceEntry(
            tokens: ["New York", "纽约", "紐約", "NYC", "JFK", "EWR"],
            regionCode: "US",
            englishName: "New York",
            chineseName: "纽约",
            coordinate: GeoCoordinate(longitude: -74.01, latitude: 40.71)
        ),
        PlaceEntry(
            tokens: ["Chicago", "芝加哥", "ORD"],
            regionCode: "US",
            englishName: "Chicago",
            chineseName: "芝加哥",
            coordinate: GeoCoordinate(longitude: -87.63, latitude: 41.88)
        ),
        PlaceEntry(
            tokens: ["Dallas", "达拉斯", "達拉斯", "DFW"],
            regionCode: "US",
            englishName: "Dallas",
            chineseName: "达拉斯",
            coordinate: GeoCoordinate(longitude: -96.80, latitude: 32.78)
        ),
        PlaceEntry(
            tokens: ["US West", "美西", "Silicon Valley", "硅谷"],
            regionCode: "US",
            englishName: "United States",
            chineseName: "美国",
            coordinate: GeoCoordinate(longitude: -122.42, latitude: 37.77)
        ),
        PlaceEntry(
            tokens: ["US East", "美东", "Virginia", "弗吉尼亚"],
            regionCode: "US",
            englishName: "United States",
            chineseName: "美国",
            coordinate: GeoCoordinate(longitude: -77.04, latitude: 38.91)
        ),
        PlaceEntry(
            tokens: ["London", "伦敦", "倫敦", "LHR", "LON"],
            regionCode: "GB",
            englishName: "London",
            chineseName: "伦敦",
            coordinate: GeoCoordinate(longitude: -0.13, latitude: 51.51)
        ),
        PlaceEntry(
            tokens: ["Frankfurt", "法兰克福", "法蘭克福", "FRA"],
            regionCode: "DE",
            englishName: "Frankfurt",
            chineseName: "法兰克福",
            coordinate: GeoCoordinate(longitude: 8.68, latitude: 50.11)
        ),
        PlaceEntry(
            tokens: ["Amsterdam", "阿姆斯特丹", "AMS"],
            regionCode: "NL",
            englishName: "Amsterdam",
            chineseName: "阿姆斯特丹",
            coordinate: GeoCoordinate(longitude: 4.90, latitude: 52.37)
        ),
        PlaceEntry(
            tokens: ["Paris", "巴黎", "CDG"],
            regionCode: "FR",
            englishName: "Paris",
            chineseName: "巴黎",
            coordinate: GeoCoordinate(longitude: 2.35, latitude: 48.86)
        ),
        PlaceEntry(
            tokens: ["Sydney", "悉尼", "SYD"],
            regionCode: "AU",
            englishName: "Sydney",
            chineseName: "悉尼",
            coordinate: GeoCoordinate(longitude: 151.21, latitude: -33.87)
        ),
        PlaceEntry(
            tokens: ["Melbourne", "墨尔本", "墨爾本", "MEL"],
            regionCode: "AU",
            englishName: "Melbourne",
            chineseName: "墨尔本",
            coordinate: GeoCoordinate(longitude: 144.96, latitude: -37.81)
        ),
        PlaceEntry(
            tokens: ["Toronto", "多伦多", "多倫多", "YYZ"],
            regionCode: "CA",
            englishName: "Toronto",
            chineseName: "多伦多",
            coordinate: GeoCoordinate(longitude: -79.38, latitude: 43.65)
        ),
        PlaceEntry(
            tokens: ["Vancouver", "温哥华", "溫哥華", "YVR"],
            regionCode: "CA",
            englishName: "Vancouver",
            chineseName: "温哥华",
            coordinate: GeoCoordinate(longitude: -123.12, latitude: 49.28)
        ),
        PlaceEntry(
            tokens: ["Bangkok", "曼谷", "BKK"],
            regionCode: "TH",
            englishName: "Bangkok",
            chineseName: "曼谷",
            coordinate: GeoCoordinate(longitude: 100.50, latitude: 13.76)
        ),
        PlaceEntry(
            tokens: ["Kuala Lumpur", "吉隆坡", "KUL"],
            regionCode: "MY",
            englishName: "Kuala Lumpur",
            chineseName: "吉隆坡",
            coordinate: GeoCoordinate(longitude: 101.69, latitude: 3.14)
        ),
        PlaceEntry(
            tokens: ["Jakarta", "雅加达", "雅加達", "CGK"],
            regionCode: "ID",
            englishName: "Jakarta",
            chineseName: "雅加达",
            coordinate: GeoCoordinate(longitude: 106.85, latitude: -6.21)
        ),
        PlaceEntry(
            tokens: ["Manila", "马尼拉", "馬尼拉", "MNL"],
            regionCode: "PH",
            englishName: "Manila",
            chineseName: "马尼拉",
            coordinate: GeoCoordinate(longitude: 120.98, latitude: 14.60)
        ),
        PlaceEntry(
            tokens: ["Mumbai", "孟买", "孟買", "BOM"],
            regionCode: "IN",
            englishName: "Mumbai",
            chineseName: "孟买",
            coordinate: GeoCoordinate(longitude: 72.88, latitude: 19.08)
        ),
        PlaceEntry(
            tokens: ["Dubai", "迪拜", "杜拜", "DXB"],
            regionCode: "AE",
            englishName: "Dubai",
            chineseName: "迪拜",
            coordinate: GeoCoordinate(longitude: 55.27, latitude: 25.20)
        ),
        PlaceEntry(
            tokens: ["Istanbul", "伊斯坦布尔", "伊斯坦堡", "IST"],
            regionCode: "TR",
            englishName: "Istanbul",
            chineseName: "伊斯坦布尔",
            coordinate: GeoCoordinate(longitude: 28.98, latitude: 41.01)
        ),
        PlaceEntry(
            tokens: ["Zurich", "苏黎世", "蘇黎世", "ZRH"],
            regionCode: "CH",
            englishName: "Zurich",
            chineseName: "苏黎世",
            coordinate: GeoCoordinate(longitude: 8.54, latitude: 47.37)
        ),
        PlaceEntry(
            tokens: ["Moscow", "莫斯科", "SVO", "MOW"],
            regionCode: "RU",
            englishName: "Moscow",
            chineseName: "莫斯科",
            coordinate: GeoCoordinate(longitude: 37.62, latitude: 55.76)
        ),
        PlaceEntry(
            tokens: ["Sao Paulo", "São Paulo", "圣保罗", "聖保羅", "GRU"],
            regionCode: "BR",
            englishName: "Sao Paulo",
            chineseName: "圣保罗",
            coordinate: GeoCoordinate(longitude: -46.63, latitude: -23.55)
        ),
    ]

    private static let regionEntries: [PlaceEntry] = [
        PlaceEntry(
            tokens: ["HK", "香港"],
            regionCode: "HK",
            englishName: "Hong Kong",
            chineseName: "香港",
            coordinate: GeoCoordinate(longitude: 114.17, latitude: 22.32)
        ),
        PlaceEntry(
            tokens: ["TW", "台湾", "台灣", "Taiwan"],
            regionCode: "TW",
            englishName: "Taiwan",
            chineseName: "台湾",
            coordinate: GeoCoordinate(longitude: 121.56, latitude: 25.03)
        ),
        PlaceEntry(
            tokens: ["MO", "澳门", "澳門", "Macau"],
            regionCode: "MO",
            englishName: "Macau",
            chineseName: "澳门",
            coordinate: GeoCoordinate(longitude: 113.54, latitude: 22.20)
        ),
        PlaceEntry(
            tokens: ["JP", "日本", "Japan"],
            regionCode: "JP",
            englishName: "Japan",
            chineseName: "日本",
            coordinate: GeoCoordinate(longitude: 139.69, latitude: 35.69)
        ),
        PlaceEntry(
            tokens: ["SG", "新加坡", "Singapore"],
            regionCode: "SG",
            englishName: "Singapore",
            chineseName: "新加坡",
            coordinate: GeoCoordinate(longitude: 103.82, latitude: 1.35)
        ),
        PlaceEntry(
            tokens: ["KR", "韩国", "韓國", "South Korea", "Korea"],
            regionCode: "KR",
            englishName: "South Korea",
            chineseName: "韩国",
            coordinate: GeoCoordinate(longitude: 126.98, latitude: 37.57)
        ),
        PlaceEntry(
            tokens: ["US", "USA", "美国", "美國", "United States"],
            regionCode: "US",
            englishName: "United States",
            chineseName: "美国",
            coordinate: GeoCoordinate(longitude: -98.58, latitude: 39.83)
        ),
        PlaceEntry(
            tokens: ["GB", "UK", "英国", "英國", "United Kingdom"],
            regionCode: "GB",
            englishName: "United Kingdom",
            chineseName: "英国",
            coordinate: GeoCoordinate(longitude: -0.13, latitude: 51.51)
        ),
        PlaceEntry(
            tokens: ["DE", "德国", "德國", "Germany"],
            regionCode: "DE",
            englishName: "Germany",
            chineseName: "德国",
            coordinate: GeoCoordinate(longitude: 10.45, latitude: 51.17)
        ),
        PlaceEntry(
            tokens: ["FR", "法国", "法國", "France"],
            regionCode: "FR",
            englishName: "France",
            chineseName: "法国",
            coordinate: GeoCoordinate(longitude: 2.35, latitude: 48.86)
        ),
        PlaceEntry(
            tokens: ["NL", "荷兰", "荷蘭", "Netherlands"],
            regionCode: "NL",
            englishName: "Netherlands",
            chineseName: "荷兰",
            coordinate: GeoCoordinate(longitude: 4.90, latitude: 52.37)
        ),
        PlaceEntry(
            tokens: ["CA", "加拿大", "Canada"],
            regionCode: "CA",
            englishName: "Canada",
            chineseName: "加拿大",
            coordinate: GeoCoordinate(longitude: -106.35, latitude: 56.13)
        ),
        PlaceEntry(
            tokens: ["AU", "澳大利亚", "澳洲", "Australia"],
            regionCode: "AU",
            englishName: "Australia",
            chineseName: "澳大利亚",
            coordinate: GeoCoordinate(longitude: 133.78, latitude: -25.27)
        ),
        PlaceEntry(
            tokens: ["IN", "印度", "India"],
            regionCode: "IN",
            englishName: "India",
            chineseName: "印度",
            coordinate: GeoCoordinate(longitude: 78.96, latitude: 20.59)
        ),
        PlaceEntry(
            tokens: ["RU", "俄罗斯", "俄羅斯", "俄国", "Russia"],
            regionCode: "RU",
            englishName: "Russia",
            chineseName: "俄罗斯",
            coordinate: GeoCoordinate(longitude: 37.62, latitude: 55.76)
        ),
        PlaceEntry(
            tokens: ["TR", "土耳其", "Turkey", "Türkiye"],
            regionCode: "TR",
            englishName: "Turkey",
            chineseName: "土耳其",
            coordinate: GeoCoordinate(longitude: 35.24, latitude: 38.96)
        ),
        PlaceEntry(
            tokens: ["TH", "泰国", "泰國", "Thailand"],
            regionCode: "TH",
            englishName: "Thailand",
            chineseName: "泰国",
            coordinate: GeoCoordinate(longitude: 100.50, latitude: 13.76)
        ),
        PlaceEntry(
            tokens: ["VN", "越南", "Vietnam"],
            regionCode: "VN",
            englishName: "Vietnam",
            chineseName: "越南",
            coordinate: GeoCoordinate(longitude: 105.83, latitude: 21.03)
        ),
        PlaceEntry(
            tokens: ["MY", "马来西亚", "馬來西亞", "Malaysia"],
            regionCode: "MY",
            englishName: "Malaysia",
            chineseName: "马来西亚",
            coordinate: GeoCoordinate(longitude: 101.69, latitude: 3.14)
        ),
        PlaceEntry(
            tokens: ["ID", "印度尼西亚", "印尼", "Indonesia"],
            regionCode: "ID",
            englishName: "Indonesia",
            chineseName: "印度尼西亚",
            coordinate: GeoCoordinate(longitude: 106.85, latitude: -6.21)
        ),
        PlaceEntry(
            tokens: ["PH", "菲律宾", "菲律賓", "Philippines"],
            regionCode: "PH",
            englishName: "Philippines",
            chineseName: "菲律宾",
            coordinate: GeoCoordinate(longitude: 120.98, latitude: 14.60)
        ),
        PlaceEntry(
            tokens: ["AE", "阿联酋", "UAE"],
            regionCode: "AE",
            englishName: "United Arab Emirates",
            chineseName: "阿联酋",
            coordinate: GeoCoordinate(longitude: 55.27, latitude: 25.20)
        ),
        PlaceEntry(
            tokens: ["CH", "瑞士", "Switzerland"],
            regionCode: "CH",
            englishName: "Switzerland",
            chineseName: "瑞士",
            coordinate: GeoCoordinate(longitude: 8.23, latitude: 46.82)
        ),
        PlaceEntry(
            tokens: ["IT", "意大利", "義大利", "Italy"],
            regionCode: "IT",
            englishName: "Italy",
            chineseName: "意大利",
            coordinate: GeoCoordinate(longitude: 12.57, latitude: 41.87)
        ),
        PlaceEntry(
            tokens: ["ES", "西班牙", "Spain"],
            regionCode: "ES",
            englishName: "Spain",
            chineseName: "西班牙",
            coordinate: GeoCoordinate(longitude: -3.70, latitude: 40.42)
        ),
        PlaceEntry(
            tokens: ["SE", "瑞典", "Sweden"],
            regionCode: "SE",
            englishName: "Sweden",
            chineseName: "瑞典",
            coordinate: GeoCoordinate(longitude: 18.07, latitude: 59.33)
        ),
        PlaceEntry(
            tokens: ["PL", "波兰", "波蘭", "Poland"],
            regionCode: "PL",
            englishName: "Poland",
            chineseName: "波兰",
            coordinate: GeoCoordinate(longitude: 21.01, latitude: 52.23)
        ),
        PlaceEntry(
            tokens: ["BR", "巴西", "Brazil"],
            regionCode: "BR",
            englishName: "Brazil",
            chineseName: "巴西",
            coordinate: GeoCoordinate(longitude: -46.63, latitude: -23.55)
        ),
        PlaceEntry(
            tokens: ["AR", "阿根廷", "Argentina"],
            regionCode: "AR",
            englishName: "Argentina",
            chineseName: "阿根廷",
            coordinate: GeoCoordinate(longitude: -58.38, latitude: -34.60)
        ),
        PlaceEntry(
            tokens: ["ZA", "南非", "South Africa"],
            regionCode: "ZA",
            englishName: "South Africa",
            chineseName: "南非",
            coordinate: GeoCoordinate(longitude: 28.05, latitude: -26.20)
        ),
        PlaceEntry(
            tokens: ["NZ", "新西兰", "紐西蘭", "New Zealand"],
            regionCode: "NZ",
            englishName: "New Zealand",
            chineseName: "新西兰",
            coordinate: GeoCoordinate(longitude: 174.76, latitude: -36.85)
        ),
        PlaceEntry(
            tokens: ["EU", "欧洲", "歐洲", "Europe"],
            regionCode: "EU",
            englishName: "Europe",
            chineseName: "欧洲",
            coordinate: GeoCoordinate(longitude: 10.45, latitude: 50.11)
        ),
    ]

    private static let regionByCode: [String: PlaceEntry] = Dictionary(
        regionEntries.map { ($0.regionCode, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    private static let extraCountryCoordinates: [String: GeoCoordinate] = [
        "AT": GeoCoordinate(longitude: 16.37, latitude: 48.21),
        "BE": GeoCoordinate(longitude: 4.35, latitude: 50.85),
        "CL": GeoCoordinate(longitude: -70.67, latitude: -33.45),
        "CN": GeoCoordinate(longitude: 116.40, latitude: 39.90),
        "CZ": GeoCoordinate(longitude: 14.44, latitude: 50.08),
        "DK": GeoCoordinate(longitude: 12.57, latitude: 55.68),
        "FI": GeoCoordinate(longitude: 24.94, latitude: 60.17),
        "GR": GeoCoordinate(longitude: 23.73, latitude: 37.98),
        "IE": GeoCoordinate(longitude: -6.26, latitude: 53.35),
        "IL": GeoCoordinate(longitude: 34.78, latitude: 32.09),
        "MX": GeoCoordinate(longitude: -99.13, latitude: 19.43),
        "NO": GeoCoordinate(longitude: 10.75, latitude: 59.91),
        "PT": GeoCoordinate(longitude: -9.14, latitude: 38.72),
        "RO": GeoCoordinate(longitude: 26.10, latitude: 44.43),
        "SA": GeoCoordinate(longitude: 46.68, latitude: 24.71),
        "UA": GeoCoordinate(longitude: 30.52, latitude: 50.45),
    ]

    private static let timeZoneCoordinates: [String: GeoCoordinate] = [
        "Asia/Shanghai": GeoCoordinate(longitude: 121.47, latitude: 31.23),
        "Asia/Chongqing": GeoCoordinate(longitude: 106.55, latitude: 29.56),
        "Asia/Harbin": GeoCoordinate(longitude: 126.64, latitude: 45.75),
        "Asia/Urumqi": GeoCoordinate(longitude: 87.62, latitude: 43.83),
        "Asia/Hong_Kong": GeoCoordinate(longitude: 114.17, latitude: 22.32),
        "Asia/Taipei": GeoCoordinate(longitude: 121.56, latitude: 25.03),
        "Asia/Tokyo": GeoCoordinate(longitude: 139.69, latitude: 35.69),
        "Asia/Seoul": GeoCoordinate(longitude: 126.98, latitude: 37.57),
        "Asia/Singapore": GeoCoordinate(longitude: 103.82, latitude: 1.35),
        "Asia/Bangkok": GeoCoordinate(longitude: 100.50, latitude: 13.76),
        "Asia/Jakarta": GeoCoordinate(longitude: 106.85, latitude: -6.21),
        "Asia/Kolkata": GeoCoordinate(longitude: 77.21, latitude: 28.61),
        "Asia/Dubai": GeoCoordinate(longitude: 55.27, latitude: 25.20),
        "Europe/London": GeoCoordinate(longitude: -0.13, latitude: 51.51),
        "Europe/Paris": GeoCoordinate(longitude: 2.35, latitude: 48.86),
        "Europe/Berlin": GeoCoordinate(longitude: 13.40, latitude: 52.52),
        "Europe/Amsterdam": GeoCoordinate(longitude: 4.90, latitude: 52.37),
        "Europe/Zurich": GeoCoordinate(longitude: 8.54, latitude: 47.37),
        "Europe/Moscow": GeoCoordinate(longitude: 37.62, latitude: 55.76),
        "Australia/Sydney": GeoCoordinate(longitude: 151.21, latitude: -33.87),
        "Australia/Melbourne": GeoCoordinate(longitude: 144.96, latitude: -37.81),
        "Pacific/Auckland": GeoCoordinate(longitude: 174.76, latitude: -36.85),
        "America/Los_Angeles": GeoCoordinate(longitude: -118.24, latitude: 34.05),
        "America/Denver": GeoCoordinate(longitude: -104.99, latitude: 39.74),
        "America/Chicago": GeoCoordinate(longitude: -87.63, latitude: 41.88),
        "America/New_York": GeoCoordinate(longitude: -74.01, latitude: 40.71),
        "America/Toronto": GeoCoordinate(longitude: -79.38, latitude: 43.65),
        "America/Vancouver": GeoCoordinate(longitude: -123.12, latitude: 49.28),
        "America/Sao_Paulo": GeoCoordinate(longitude: -46.63, latitude: -23.55),
    ]
}
