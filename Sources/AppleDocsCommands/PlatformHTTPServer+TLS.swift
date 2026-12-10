public import AemiHTTP
import AppleDocsCore
public import AppleDocsSetup
import HTTPQUIC
import HTTPTLS

extension PlatformHTTPServer {
    /// Builds a ``TransportTLS`` configuration from PEM certificate-chain and private-key files
    /// using ``BoundedFileReader`` (bounded reads, RFC 7468).
    public static func loadPEMTLS(
        certificatePath: String,
        privateKeyPath: String,
        postQuantumOnly: Bool = false
    ) throws(SetupError) -> TransportTLS {
        let certPEM: String
        let keyPEM: String
        do {
            certPEM = try BoundedFileReader.readUTF8(atPath: certificatePath, maxBytes: 1_048_576)
            keyPEM = try BoundedFileReader.readUTF8(atPath: privateKeyPath, maxBytes: 262_144)
        } catch {
            throw .ioFailure("failed to read TLS PEM files: \(error)")
        }
        return TransportTLS(
            pem: TransportTLS.PEMIdentity(
                certificateChainPEM: certPEM,
                privateKeyPEM: keyPEM
            ),
            postQuantumOnly: postQuantumOnly
        )
    }

    /// Selects the optimal `AemiHTTP` transport backbone for `options`:
    /// - Cleartext: `TransportBackbone.recommended` (shared-kqueue multi-worker work-stealing on
    ///   Darwin; `posixEpoll` on Linux).
    /// - PEM TLS: `.portableTLS` (pure-Swift TLS 1.3 + `AemiMLKEM` + `AemiAEAD`, zero BoringSSL).
    /// - PKCS#12 TLS on Darwin: `.networkFramework`.
    static func selectBackbone(for options: Options) -> TransportBackbone {
        guard let tls = options.tls else {
            return .recommended
        }
        if tls.pemIdentity != nil {
            return .portableTLS
        }
        #if canImport(Network)
            return .networkFramework
        #else
            return .portableTLS
        #endif
    }

    /// Instantiates a QUIC/HTTP/3 server transport when `options.tls != nil && options.enableHTTP3`.
    ///
    /// Uses `PortableQUICServerTransport` (pure-Swift QUIC v1 + `AemiMLKEM` + `AemiAEAD`, RFC 9001
    /// §6.6 AEAD limits + RFC 9000 §21.4 control-frame flood budget) on both macOS and Linux when a
    /// PEM identity is provided, falling back to `QUICTransportFactory.make` for Darwin PKCS#12.
    static func makeQUICTransport(
        host: String,
        port: UInt16,
        configuration: TransportConfiguration,
        options: Options
    ) throws(TLSIdentityError) -> (any QUICServerTransport)? {
        guard let tls = options.tls, options.enableHTTP3 else {
            return nil
        }
        if let pem = tls.pemIdentity {
            let identity = try TLSCertificateIdentity(
                certificateChainPEM: pem.certificateChainPEM,
                privateKeyPEM: pem.privateKeyPEM
            )
            let selector = TLSIdentityCatalog(defaultIdentity: identity)
            return PortableQUICServerTransport(
                host: host,
                port: port,
                identitySelector: selector,
                alpnProtocols: ["h3"],
                postQuantumOnly: tls.postQuantumOnly
            )
        }
        #if canImport(Network)
            return QUICTransportFactory.make(configuration, limits: .maximumThroughput)
        #else
            return nil
        #endif
    }
}
