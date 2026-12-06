import Foundation
import Mihomo
import Testing

@Test func decodesTheTrafficStream() throws {
    let samples = try Recorded.messages("WS-traffic").map {
        try JSONDecoder().decode(TrafficSample.self, from: $0)
    }

    #expect(samples.count == 3)
    #expect(samples[0].up == 225 && samples[0].down == 135)
    #expect(samples[0].upTotal == 225 && samples[0].downTotal == 135)
    #expect(samples[1].up == 0 && samples[1].down == 0, "an idle second still repeats the totals")
    #expect(samples[1].upTotal == 225 && samples[1].downTotal == 135)
}

@Test func decodesTheMemoryStream() throws {
    let samples = try Recorded.messages("WS-memory").map {
        try JSONDecoder().decode(MemorySample.self, from: $0)
    }

    #expect(samples.count == 3)
    #expect(samples.contains { $0.inuse > 0 }, "the core reports its resident memory once it has started")
    #expect(samples.allSatisfy { $0.inuse >= 0 })
    #expect(samples.allSatisfy { $0.oslimit == 0 })
}

@Test func decodesTheLogStream() throws {
    let messages = try Recorded.messages("WS-logs").map {
        try JSONDecoder().decode(LogMessage.self, from: $0)
    }

    #expect(messages.count == 3)
    let message = try #require(messages.first)
    #expect(message.type == "info")
    #expect(message.level == .info)
    #expect(
        message.payload.contains("match IPCIDR(127.0.0.0/8) using DIRECT"),
        "mihomo names the matched rule and the proxy it chose")
}

@Test func anUnknownLogLevelStillDecodes() throws {
    let message = try JSONDecoder().decode(LogMessage.self, from: Data(#"{"type": "trace", "payload": "x"}"#.utf8))

    #expect(message.type == "trace")
    #expect(message.level == .other("trace"))
}

@Test func missingTrafficDownFailsLoudly() {
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(TrafficSample.self, from: Data(#"{"up": 0, "upTotal": 0, "downTotal": 0}"#.utf8))
    }
}
