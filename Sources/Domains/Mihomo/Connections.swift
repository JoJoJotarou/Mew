/// mihomo's answer to `GET /connections` and its `connections` WebSocket stream.
public struct ConnectionSnapshot: Equatable, Sendable, Decodable {
    /// Bytes downloaded and uploaded by every connection the core has seen.
    public let downloadTotal: Int
    public let uploadTotal: Int
    /// Resident memory of the core in bytes, when it reports one.
    public let memory: Int?
    /// The connections open right now.
    public let connections: [Connection]

    public init(downloadTotal: Int, uploadTotal: Int, memory: Int?, connections: [Connection]) {
        self.downloadTotal = downloadTotal
        self.uploadTotal = uploadTotal
        self.memory = memory
        self.connections = connections
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        downloadTotal = try container.decode(Int.self, forKey: .downloadTotal)
        uploadTotal = try container.decode(Int.self, forKey: .uploadTotal)
        memory = try container.decodeIfPresent(Int.self, forKey: .memory)
        // mihomo sends `"connections": null` rather than `[]` when nothing is open, so null
        // decodes as no connections. A missing key is still a malformed payload.
        guard container.contains(.connections) else {
            throw DecodingError.keyNotFound(
                CodingKeys.connections,
                DecodingError.Context(
                    codingPath: container.codingPath, debugDescription: "no connections key"))
        }
        connections = try container.decodeIfPresent([Connection].self, forKey: .connections) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case downloadTotal, uploadTotal, memory, connections
    }
}

public struct Connection: Equatable, Sendable, Decodable {
    public let id: String
    public let upload: Int
    public let download: Int
    /// When the connection opened, as the string mihomo sent (RFC 3339 in the core's time zone).
    public let start: String
    /// The proxy and the groups that led to it, in the order mihomo lists them.
    public let chains: [String]
    /// The type of the rule that matched, such as `IPCIDR`.
    public let rule: String
    public let rulePayload: String
    public let metadata: ConnectionMetadata

    public init(
        id: String, upload: Int, download: Int, start: String, chains: [String], rule: String,
        rulePayload: String, metadata: ConnectionMetadata
    ) {
        self.id = id
        self.upload = upload
        self.download = download
        self.start = start
        self.chains = chains
        self.rule = rule
        self.rulePayload = rulePayload
        self.metadata = metadata
    }
}

/// The `metadata` block of a connection: where it comes from and where it goes.
public struct ConnectionMetadata: Equatable, Sendable, Decodable {
    /// `tcp` or `udp`.
    public let network: String
    /// How the connection came in, such as `HTTPS` for an HTTP CONNECT on the mixed port.
    public let type: String
    public let sourceIP: String
    /// mihomo sends ports as strings, not numbers.
    public let sourcePort: String
    public let destinationIP: String
    public let destinationPort: String
    /// The host the client asked for; empty when it is not known.
    public let host: String
    /// The process that opened the connection; empty when process matching is off.
    public let process: String
    public let processPath: String

    public init(
        network: String, type: String, sourceIP: String, sourcePort: String, destinationIP: String,
        destinationPort: String, host: String, process: String, processPath: String
    ) {
        self.network = network
        self.type = type
        self.sourceIP = sourceIP
        self.sourcePort = sourcePort
        self.destinationIP = destinationIP
        self.destinationPort = destinationPort
        self.host = host
        self.process = process
        self.processPath = processPath
    }
}
