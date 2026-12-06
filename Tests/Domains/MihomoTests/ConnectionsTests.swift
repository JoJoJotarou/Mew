import Foundation
import Mihomo
import Testing

@Test func decodesTheConnectionSnapshotOfTheRestController() throws {
    let snapshot = try JSONDecoder().decode(ConnectionSnapshot.self, from: Recorded.body("GET-connections"))

    #expect(snapshot.downloadTotal == 27)
    #expect(snapshot.uploadTotal == 45)
    #expect(snapshot.memory >= 0)
    #expect(snapshot.connections.count == 1)

    let connection = try #require(snapshot.connections.first)
    #expect(!connection.id.isEmpty)
    #expect(connection.upload == 45)
    #expect(connection.download == 27)
    #expect(!connection.start.isEmpty, "kept as the string mihomo sent")
    #expect(connection.chains == ["DIRECT"])
    #expect(connection.rule == "IPCIDR")
    #expect(connection.rulePayload == "127.0.0.0/8")

    let metadata = connection.metadata
    #expect(metadata.network == "tcp")
    #expect(metadata.type == "HTTPS")
    #expect(metadata.sourceIP == "127.0.0.1")
    #expect((Int(metadata.sourcePort) ?? 0) > 0, "mihomo sends ports as strings")
    #expect(metadata.destinationIP == "127.0.0.1")
    #expect((Int(metadata.destinationPort) ?? 0) > 0)
    #expect(metadata.host == "")
    #expect(metadata.process == "")
    #expect(metadata.processPath == "")
}

@Test func decodesEverySnapshotOfTheConnectionsStream() throws {
    let snapshots = try Recorded.messages("WS-connections").map {
        try JSONDecoder().decode(ConnectionSnapshot.self, from: $0)
    }

    #expect(snapshots.count == 3)
    #expect(snapshots[0].connections.count == 2, "the first message still carries the short-lived connection")
    #expect(snapshots[2].memory > 0, "the core reports its resident memory once it has started")
    #expect(snapshots[2].connections.count == 1)
}

@Test func missingDestinationFailsLoudly() {
    let broken = """
        {"downloadTotal": 0, "uploadTotal": 0, "connections": [
            {"id": "x", "upload": 0, "download": 0, "start": "", "chains": [], "rule": "", "rulePayload": "",
             "metadata": {"network": "tcp", "type": "HTTP", "sourceIP": "127.0.0.1", "sourcePort": "1",
                          "host": "", "process": "", "processPath": ""}}
        ]}
        """
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(ConnectionSnapshot.self, from: Data(broken.utf8))
    }
}
