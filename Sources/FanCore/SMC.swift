import CSMC
import Darwin

protocol FanIO {
    func read(_ key: String) -> Double?
    func write(_ key: String, _ value: Double) -> Bool
}

final class SystemSMC: FanIO {
    private var connection: UInt32 = 0
    deinit { ciru_smc_close(connection) }

    func read(_ key: String) -> Double? {
        var value: Float = 0
        return ciru_smc_read(&connection, key, &value) ? Double(value) : nil
    }

    func write(_ key: String, _ value: Double) -> Bool {
        ciru_smc_write_fan(&connection, key, Float(value))
    }

    static func systemString(_ key: String) -> String {
        var bytes = [CChar](repeating: 0, count: 256)
        var size = bytes.count
        guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return "" }
        return String(cString: bytes)
    }

    static var productName: String {
        var bytes = [CChar](repeating: 0, count: 256)
        ciru_product_name(&bytes, bytes.count)
        return String(cString: bytes)
    }
}
