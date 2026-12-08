import Darwin
import Dispatch
import Foundation
import Helper
import os

private let logger = Logger(subsystem: HelperIdentity.machServiceName, category: "main")

private func makeShutdownSource(for sig: Int32, server: HelperXPCServer) -> any DispatchSourceSignal {
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        logger.notice("Received signal \(sig, privacy: .public); shutting down network-helper")
        server.invalidate()
        exit(0)
    }
    source.resume()
    return source
}

private func run() -> Never {
    signal(SIGPIPE, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)

    let authorizer = LiveConnectionAuthorizer.forHelperExecutable()
    let server = HelperXPCServer(
        machServiceName: HelperIdentity.machServiceName,
        authorizer: authorizer,
        handler: UnimplementedCommandHandler(),
        hostAppBundlePath: authorizer.hostAppBundlePath
    )

    let termSource = makeShutdownSource(for: SIGTERM, server: server)
    let intSource = makeShutdownSource(for: SIGINT, server: server)

    logger.notice(
        "Starting network-helper for \(HelperIdentity.machServiceName, privacy: .public) (host bundle resolved: \(authorizer.hostAppBundlePath != nil, privacy: .public))"
    )

    return withExtendedLifetime((termSource, intSource)) {
        server.resume()
        dispatchMain()
    }
}

run()
