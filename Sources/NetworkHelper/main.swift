import Darwin
import Dispatch
import Foundation
import Helper
import os

private let logger = Logger(subsystem: HelperIdentity.machServiceName, category: "main")

private func makeShutdownSource(
    for sig: Int32,
    server: HelperXPCServer,
    router: HelperCommandRouter,
    shuttingDown: OSAllocatedUnfairLock<Bool>
) -> any DispatchSourceSignal {
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        let shouldShutdown = shuttingDown.withLock { already -> Bool in
            guard !already else { return false }
            already = true
            return true
        }
        guard shouldShutdown else { return }
        logger.notice("Received signal \(sig, privacy: .public); stopping core and shutting down network-helper")
        router.beginShutdown()
        server.invalidate()
        Task {
            await router.shutdown()
            Darwin.exit(0)
        }
    }
    source.resume()
    return source
}

private func run() -> Never {
    signal(SIGPIPE, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)

    let authorizer = LiveConnectionAuthorizer.forHelperExecutable()
    let minimumCoreVersion = BinaryIntegrityVerifier.readHostAppCoreVersion(
        fromAppBundlePath: authorizer.hostAppBundlePath
    )
    // Production code-signature policy (see D1 and App/AGENTS.md):
    // - Developer ID builds (`TEAM_ID` non-empty): enforces `anchor apple generic` + leaf `subject.OU`.
    // - Ad-hoc builds (`TEAM_ID` empty): `requireValidCodeSignature: true` still runs
    //   `SecStaticCodeCheckValidity(staticCode, [], nil)` on the staged binary so unsigned or
    //   corrupted binaries are rejected; the ad-hoc trust boundary is the installed app bundle
    //   paired with the caller's pinned CDHash.
    let verifier = BinaryIntegrityVerifier(
        requiredTeamIdentifier: authorizer.expectedTeamIdentifier,
        requireValidCodeSignature: true,
        minimumCoreVersion: minimumCoreVersion
    )
    let coreExecutor = RootCoreExecutor(
        layout: HelperPaths.Layout(baseDirectory: HelperPaths.rootDirectory),
        hostAppBundlePath: authorizer.hostAppBundlePath,
        requireGeoFiles: authorizer.hostAppBundlePath != nil,
        verifier: verifier
    )
    let router = HelperCommandRouter(coreExecutor: coreExecutor)
    let shuttingDown = OSAllocatedUnfairLock(initialState: false)

    let server = HelperXPCServer(
        machServiceName: HelperIdentity.machServiceName,
        authorizer: authorizer,
        handler: router,
        hostAppBundlePath: authorizer.hostAppBundlePath,
        onConnectionInvalidated: {
            logger.notice("Last XPC client disconnected; stopping any running root core")
            Task {
                _ = await router.stopCore()
            }
        }
    )

    let termSource = makeShutdownSource(for: SIGTERM, server: server, router: router, shuttingDown: shuttingDown)
    let intSource = makeShutdownSource(for: SIGINT, server: server, router: router, shuttingDown: shuttingDown)

    logger.notice(
        "Starting network-helper for \(HelperIdentity.machServiceName, privacy: .public) (host bundle resolved: \(authorizer.hostAppBundlePath != nil, privacy: .public))"
    )

    return withExtendedLifetime((termSource, intSource)) {
        server.resume()
        dispatchMain()
    }
}

run()
