/// What Cloudflare's `/cdn-cgi/trace` answered through one exit.
struct TraceResult: Hashable, Sendable {
    let ip: String
    /// ISO 3166-1 alpha-2 of the IP's registration: the country websites see.
    let loc: String
    /// IATA code of the Cloudflare data centre the request reached: the closest physical
    /// hint, city level.
    let colo: String
    /// Whether the request came through Cloudflare WARP.
    let warp: Bool

    init(ip: String, loc: String, colo: String, warp: Bool = false) {
        self.ip = ip
        self.loc = loc.uppercased()
        self.colo = colo.uppercased()
        self.warp = warp
    }

    /// The trace's `key=value` lines; nil without `ip`, `loc` and `colo`.
    init?(body: String) {
        var fields: [Substring: Substring] = [:]
        for line in body.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            fields[line[..<equals]] = line[line.index(after: equals)...]
        }
        guard let ip = fields["ip"], let loc = fields["loc"], let colo = fields["colo"],
            loc.count == 2, colo.count == 3
        else { return nil }
        self.init(ip: String(ip), loc: String(loc), colo: String(colo), warp: (fields["warp"] ?? "off") != "off")
    }
}

/// One probe through an exit: a trace, or a failure (timeout, no route, a page that was
/// not a trace).
enum ProbeAttempt: Hashable, Sendable {
    case trace(TraceResult)
    case failed
}

/// Where an exit really is. Mew probes each exit in use 2–3 times through an inbound
/// pinned to it and keeps the majority data centre; until then, or if every probe
/// failed, the node's name is the only hint.
enum ExitLocation: Equatable, Sendable {
    case measured(MeasuredExit)
    case approximate(Approximation)

    struct Approximation: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case notProbed
            case failed
        }

        /// nil when the name names no place either.
        let guess: Places.Guess?
        let reason: Reason
    }

    static func resolve(nodeName: String, attempts: [ProbeAttempt]) -> ExitLocation {
        let traces = attempts.compactMap { attempt -> TraceResult? in
            if case .trace(let trace) = attempt { return trace }
            return nil
        }
        guard let majority = majorityColo(of: traces) else {
            return .approximate(
                Approximation(
                    guess: Places.guessPlace(fromNodeName: nodeName),
                    reason: attempts.isEmpty ? .notProbed : .failed))
        }
        // The IP the majority data centre saw; the first such trace speaks for it.
        let representative = traces.first { $0.colo == majority } ?? traces[0]
        let coloCountry = Places.airportCountry(majority)
        let point = Places.airport(majority) ?? Places.country(representative.loc)
        return .measured(
            MeasuredExit(
                colo: majority,
                point: point,
                coloCountry: coloCountry,
                ipCountry: representative.loc,
                ip: representative.ip,
                hasSeveralExits: Set(traces.map(\.colo)).count > 1 || Set(traces.map(\.ip)).count > 1,
                namedCountry: Places.guessPlace(fromNodeName: nodeName)?.country
            ))
    }

    /// The most common data centre; on a tie, the one seen first.
    private static func majorityColo(of traces: [TraceResult]) -> String? {
        var counts: [String: Int] = [:]
        for trace in traces { counts[trace.colo, default: 0] += 1 }
        var best: (colo: String, count: Int)?
        for trace in traces where counts[trace.colo, default: 0] > (best?.count ?? 0) {
            best = (trace.colo, counts[trace.colo, default: 0])
        }
        return best?.colo
    }

    /// Where to draw it: the data centre's city, else the guess.
    var point: GeoPoint? {
        switch self {
        case .measured(let exit): exit.point
        case .approximate(let approximation): approximation.guess?.point
        }
    }

    var isApproximate: Bool {
        if case .approximate = self { return true }
        return false
    }
}

/// An exit the probes reached.
struct MeasuredExit: Equatable, Sendable {
    let colo: String
    /// The data centre's city; the IP country's label point for a code the table lacks;
    /// nil only if neither is known.
    let point: GeoPoint?
    let coloCountry: String?
    /// The country websites see.
    let ipCountry: String
    let ip: String
    /// The probes disagreed: more than one data centre or more than one IP, as a node
    /// that balances over several servers does.
    let hasSeveralExits: Bool
    /// The country the node's name claims, if it names one.
    let namedCountry: String?

    /// The IP is registered in one country and the traffic reached Cloudflare in another.
    var ipAndColoDiffer: Bool { coloCountry.map { $0 != ipCountry } ?? false }

    /// The name promises a country that websites do not see. The measurement wins.
    var contradictsName: Bool { namedCountry.map { $0 != ipCountry } ?? false }

    /// The data centre's city or its country, in the panel's language; the IP's country
    /// for a data centre the table lacks.
    var placeName: String {
        coloCountry == nil ? Places.countryName(ipCountry) : Places.placeName(ofAirport: colo)
    }
}
