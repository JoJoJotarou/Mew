import Foundation

/// Cities that proxy node names use, with the spelling they appear in and the IATA code
/// of the Cloudflare data centre that serves them, whose point comes from
/// `Places.airport(_:)`. Curated by hand: only cities node names actually mention, and
/// only those with a data centre, since `places.json` keeps no other airports. A city
/// without one falls back to its country.
struct City {
    let chinese: String
    let english: String
    let airport: String
}

extension City {
    /// The airport of the city a node name mentions; the longest spelling wins, so a
    /// name holding both a city and a country picks the city.
    static func airportCode(in name: String) -> String? {
        var best: (length: Int, code: String)?
        for city in all {
            for spelling in [city.chinese, city.english] {
                guard spelling.count > (best?.length ?? 0),
                    name.range(of: spelling, options: .caseInsensitive) != nil
                else { continue }
                best = (spelling.count, city.airport)
            }
        }
        return best?.code
    }

    static let all: [City] = [
        City(chinese: "香港", english: "Hong Kong", airport: "HKG"),
        City(chinese: "台北", english: "Taipei", airport: "TPE"),
        City(chinese: "东京", english: "Tokyo", airport: "NRT"),
        City(chinese: "大阪", english: "Osaka", airport: "KIX"),
        City(chinese: "首尔", english: "Seoul", airport: "ICN"),
        City(chinese: "新加坡", english: "Singapore", airport: "SIN"),
        City(chinese: "吉隆坡", english: "Kuala Lumpur", airport: "KUL"),
        City(chinese: "曼谷", english: "Bangkok", airport: "BKK"),
        City(chinese: "雅加达", english: "Jakarta", airport: "CGK"),
        City(chinese: "马尼拉", english: "Manila", airport: "MNL"),
        City(chinese: "河内", english: "Hanoi", airport: "HAN"),
        City(chinese: "胡志明市", english: "Ho Chi Minh City", airport: "SGN"),
        City(chinese: "金边", english: "Phnom Penh", airport: "PNH"),
        City(chinese: "达卡", english: "Dhaka", airport: "DAC"),
        City(chinese: "加德满都", english: "Kathmandu", airport: "KTM"),
        City(chinese: "科伦坡", english: "Colombo", airport: "CMB"),
        City(chinese: "孟买", english: "Mumbai", airport: "BOM"),
        City(chinese: "新德里", english: "New Delhi", airport: "DEL"),
        City(chinese: "班加罗尔", english: "Bangalore", airport: "BLR"),
        City(chinese: "卡拉奇", english: "Karachi", airport: "KHI"),
        City(chinese: "迪拜", english: "Dubai", airport: "DXB"),
        City(chinese: "伊斯坦布尔", english: "Istanbul", airport: "IST"),
        City(chinese: "莫斯科", english: "Moscow", airport: "DME"),
        City(chinese: "圣彼得堡", english: "Saint Petersburg", airport: "LED"),
        City(chinese: "伦敦", english: "London", airport: "LHR"),
        City(chinese: "法兰克福", english: "Frankfurt", airport: "FRA"),
        City(chinese: "阿姆斯特丹", english: "Amsterdam", airport: "AMS"),
        City(chinese: "巴黎", english: "Paris", airport: "CDG"),
        City(chinese: "马德里", english: "Madrid", airport: "MAD"),
        City(chinese: "巴塞罗那", english: "Barcelona", airport: "BCN"),
        City(chinese: "米兰", english: "Milan", airport: "MXP"),
        City(chinese: "罗马", english: "Rome", airport: "FCO"),
        City(chinese: "苏黎世", english: "Zurich", airport: "ZRH"),
        City(chinese: "维也纳", english: "Vienna", airport: "VIE"),
        City(chinese: "慕尼黑", english: "Munich", airport: "MUC"),
        City(chinese: "斯德哥尔摩", english: "Stockholm", airport: "ARN"),
        City(chinese: "奥斯陆", english: "Oslo", airport: "OSL"),
        City(chinese: "哥本哈根", english: "Copenhagen", airport: "CPH"),
        City(chinese: "赫尔辛基", english: "Helsinki", airport: "HEL"),
        City(chinese: "都柏林", english: "Dublin", airport: "DUB"),
        City(chinese: "里斯本", english: "Lisbon", airport: "LIS"),
        City(chinese: "布鲁塞尔", english: "Brussels", airport: "BRU"),
        City(chinese: "华沙", english: "Warsaw", airport: "WAW"),
        City(chinese: "布拉格", english: "Prague", airport: "PRG"),
        City(chinese: "布达佩斯", english: "Budapest", airport: "BUD"),
        City(chinese: "基辅", english: "Kyiv", airport: "KBP"),
        City(chinese: "洛杉矶", english: "Los Angeles", airport: "LAX"),
        City(chinese: "圣何塞", english: "San Jose", airport: "SJC"),
        City(chinese: "旧金山", english: "San Francisco", airport: "SFO"),
        City(chinese: "西雅图", english: "Seattle", airport: "SEA"),
        City(chinese: "纽约", english: "New York", airport: "EWR"),
        City(chinese: "芝加哥", english: "Chicago", airport: "ORD"),
        City(chinese: "达拉斯", english: "Dallas", airport: "DFW"),
        City(chinese: "多伦多", english: "Toronto", airport: "YYZ"),
        City(chinese: "温哥华", english: "Vancouver", airport: "YVR"),
        City(chinese: "蒙特利尔", english: "Montreal", airport: "YUL"),
        City(chinese: "墨西哥城", english: "Mexico City", airport: "MEX"),
        City(chinese: "圣保罗", english: "Sao Paulo", airport: "GRU"),
        City(chinese: "布宜诺斯艾利斯", english: "Buenos Aires", airport: "EZE"),
        City(chinese: "圣地亚哥", english: "Santiago", airport: "SCL"),
        City(chinese: "利马", english: "Lima", airport: "LIM"),
        City(chinese: "波哥大", english: "Bogota", airport: "BOG"),
        City(chinese: "约翰内斯堡", english: "Johannesburg", airport: "JNB"),
        City(chinese: "开罗", english: "Cairo", airport: "CAI"),
        City(chinese: "内罗毕", english: "Nairobi", airport: "NBO"),
        City(chinese: "拉各斯", english: "Lagos", airport: "LOS"),
        City(chinese: "悉尼", english: "Sydney", airport: "SYD"),
        City(chinese: "墨尔本", english: "Melbourne", airport: "MEL"),
        City(chinese: "布里斯班", english: "Brisbane", airport: "BNE"),
        City(chinese: "珀斯", english: "Perth", airport: "PER"),
        City(chinese: "奥克兰", english: "Auckland", airport: "AKL"),
        City(chinese: "北京", english: "Beijing", airport: "PKX"),
        City(chinese: "上海", english: "Shanghai", airport: "SHA"),
        City(chinese: "广州", english: "Guangzhou", airport: "CAN"),
        City(chinese: "深圳", english: "Shenzhen", airport: "SZX"),
        City(chinese: "杭州", english: "Hangzhou", airport: "HGH"),
        City(chinese: "武汉", english: "Wuhan", airport: "WUH"),
        City(chinese: "成都", english: "Chengdu", airport: "CTU"),
        City(chinese: "重庆", english: "Chongqing", airport: "CKG"),
        City(chinese: "西安", english: "Xi'an", airport: "XIY"),
        City(chinese: "青岛", english: "Qingdao", airport: "TAO"),
        City(chinese: "昆明", english: "Kunming", airport: "KMG"),
    ]
}
