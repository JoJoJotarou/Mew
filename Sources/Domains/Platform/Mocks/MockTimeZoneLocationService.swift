#if DEBUG
    /// A fixed place for 本机, Shanghai unless told otherwise, so renders do not follow the
    /// time zone of the Mac running them.
    public struct MockTimeZoneLocationService: TimeZoneLocationService {
        public static let shanghai = ZoneLocation(longitude: 121.47, latitude: 31.23)

        private let location: ZoneLocation?
        private let error: TimeZoneLocationError?

        public init(location: ZoneLocation? = Self.shanghai, error: TimeZoneLocationError? = nil) {
            self.location = location
            self.error = error
        }

        public func currentLocation() throws(TimeZoneLocationError) -> ZoneLocation? {
            if let error { throw error }
            return location
        }
    }
#endif
