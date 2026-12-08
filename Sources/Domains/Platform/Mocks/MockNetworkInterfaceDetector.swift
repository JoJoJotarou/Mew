#if DEBUG
    import os

    /// In-memory `NetworkInterfaceDetector` for previews, tests, and `UI_TESTING=1`.
    public final class MockNetworkInterfaceDetector: NetworkInterfaceDetector {
        private let storedVPNs: OSAllocatedUnfairLock<[DetectedVPN]>

        public var vpns: [DetectedVPN] {
            get { storedVPNs.withLock { $0 } }
            set { storedVPNs.withLock { $0 = newValue } }
        }

        public init(vpns: [DetectedVPN] = []) {
            storedVPNs = OSAllocatedUnfairLock(initialState: vpns)
        }

        public func detectVPNs(excludingInterfaces: Set<String>) -> [DetectedVPN] {
            storedVPNs.withLock { current in
                current.filter { !excludingInterfaces.contains($0.interfaceName) }
            }
        }
    }
#endif
