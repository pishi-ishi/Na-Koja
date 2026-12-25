import Foundation

public enum Units {
    public static let knotsPerMps = 3600.0 / 1852.0
    public static let metresPerNauticalMile = 1852.0
}

public enum Geo {
    static let earthRadius = 6_371_008.8

    /// Great-circle distance in metres.
    public static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180
        let dLat = (lat2 - lat1) * r, dLon = (lon2 - lon1) * r
        let h = pow(sin(dLat / 2), 2) + cos(lat1 * r) * cos(lat2 * r) * pow(sin(dLon / 2), 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }
}
