import CommonCrypto

public enum CryptoError: Error, Equatable {
    case invalidKeyLength
    case notBlockAligned
    case commonCrypto(status: Int32)
    case invalidPublicKey
    case invalidPrivateKey
    case invalidSharedSecret
    case badEncryptedLength
    case checksumMismatch
    case counterOutsideWindow
}

/// AES-128-ECB without padding, the only block primitive the strap uses.
enum AES128 {
    static func encrypt(key: [UInt8], data: [UInt8]) throws(CryptoError) -> [UInt8] {
        try crypt(CCOperation(kCCEncrypt), key: key, data: data)
    }

    static func decrypt(key: [UInt8], data: [UInt8]) throws(CryptoError) -> [UInt8] {
        try crypt(CCOperation(kCCDecrypt), key: key, data: data)
    }

    private static func crypt(_ operation: CCOperation, key: [UInt8], data: [UInt8]) throws(CryptoError) -> [UInt8] {
        guard key.count == kCCKeySizeAES128 else { throw .invalidKeyLength }
        guard data.count.isMultiple(of: kCCBlockSizeAES128) else { throw .notBlockAligned }
        var output = [UInt8](repeating: 0, count: data.count)
        var written = 0
        let status = CCCrypt(
            operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
            key, key.count, nil,
            data, data.count,
            &output, output.count, &written
        )
        guard status == kCCSuccess, written == data.count else { throw .commonCrypto(status: status) }
        return output
    }
}
