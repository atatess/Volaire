import CryptoKit
import Foundation
import Security

/// Verifies an RS256 ID token against OpenAI's published keys. Every failure is
/// `invalidIdentity`.
struct IDTokenValidator {
    let clientID: String
    let nonce: String
    let accessToken: String
    let now: Date

    private static let clockSkew: TimeInterval = 60

    private struct Header: Decodable {
        let alg: String
        let kid: String
    }

    private struct Claims: Decodable {
        let iss: String
        let sub: String
        let aud: Audience
        let azp: String?
        let exp: Double
        let iat: Double
        let nbf: Double?
        let nonce: String
        let at_hash: String?
    }

    private struct Audience: Decodable {
        let values: [String]
        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let one = try? container.decode(String.self) {
                values = [one]
            } else {
                values = try container.decode([String].self)
            }
        }
    }

    private struct KeySet: Decodable {
        struct Key: Decodable {
            let kty: String
            let kid: String?
            let use: String?
            let alg: String?
            let n: String?
            let e: String?
        }
        let keys: [Key]
    }

    func subject(of token: String, jwks: Data) throws -> String {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let headerData = Data(base64URL: parts[0]),
              let payload = Data(base64URL: parts[1]),
              let signature = Data(base64URL: parts[2]),
              let header = try? JSONDecoder().decode(Header.self, from: headerData),
              let headerFields = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              // `crit` names extensions a verifier must understand. None are supported.
              headerFields["crit"] == nil,
              header.alg == "RS256",
              let key = Self.key(id: header.kid, in: jwks),
              SecKeyVerifySignature(
                  key, .rsaSignatureMessagePKCS1v15SHA256,
                  Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil),
              let claims = try? JSONDecoder().decode(Claims.self, from: payload),
              accepts(claims)
        else { throw PlanSignInError.invalidIdentity }
        return claims.sub
    }

    private func accepts(_ claims: Claims) -> Bool {
        let time = now.timeIntervalSince1970
        return claims.iss == OpenAI.issuer
            && claims.aud.values == [clientID]
            && (claims.azp == nil || claims.azp == clientID)
            && claims.exp > time
            && claims.iat <= time + Self.clockSkew
            && (claims.nbf ?? 0) <= time + Self.clockSkew
            && claims.nonce == nonce
            && !claims.sub.isEmpty
            && (claims.at_hash == nil || claims.at_hash == accessTokenHash)
    }

    private var accessTokenHash: String {
        Data(SHA256.hash(data: Data(accessToken.utf8)).prefix(16)).base64URL
    }

    private static func key(id: String, in jwks: Data) -> SecKey? {
        guard let set = try? JSONDecoder().decode(KeySet.self, from: jwks) else { return nil }
        let matches = set.keys.filter { $0.kid == id }
        guard matches.count == 1, let match = matches.first, match.kty == "RSA",
              match.use ?? "sig" == "sig", match.alg ?? "RS256" == "RS256",
              let modulus = match.n.flatMap({ Data(base64URL: $0) })?.drop(while: { $0 == 0 }),
              let exponent = match.e.flatMap({ Data(base64URL: $0) })?.drop(while: { $0 == 0 }),
              modulus.count >= 256, !exponent.isEmpty
        else { return nil }
        // SecKey takes RSA public keys as a PKCS #1 SEQUENCE of two INTEGERs.
        let encoded = der(0x30, der(0x02, unsigned(modulus)) + der(0x02, unsigned(exponent)))
        return SecKeyCreateWithData(encoded as CFData, [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ] as CFDictionary, nil)
    }

    private static func unsigned(_ value: Data) -> Data {
        value.first! & 0x80 == 0 ? Data(value) : Data([0]) + value
    }

    private static func der(_ tag: UInt8, _ body: Data) -> Data {
        guard body.count >= 0x80 else { return Data([tag, UInt8(body.count)]) + body }
        var length = Data()
        var rest = body.count
        while rest > 0 {
            length.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return Data([tag, 0x80 | UInt8(length.count)]) + length + body
    }
}
