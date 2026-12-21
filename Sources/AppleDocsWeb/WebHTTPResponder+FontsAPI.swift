import AemiHTTP
import AemiJSONCore
import AppleDocsCommands
import AppleDocsCore
import AppleDocsOutput
import AppleDocsStorage
import Foundation

/// Apple Fonts HTTP API routes (`/api/fonts/*`).
extension WebHTTPResponder {
    func handleFontsAPI(path: String, query: [String: String]) async throws -> ServerResponse {
        switch path {
            case "/api/fonts":
                let payload = try await reader.withConnection { try ToolPayloads.appleFonts(on: $0) }
                return .json(Array(JavaScriptJSON.stringify(payload).utf8), status: .ok)
            case "/api/fonts/faces.css":
                return try await handleAPIFontsFacesCSS()
            case "/api/fonts/text.svg":
                return await handleAPIFontTextSVG(query: query)
            case "/api/fonts/subset":
                let body = #"{"error":"Font subsetting requires Python fontTools (pyftsubset) on this host."}"#
                return .json(Array(body.utf8), status: .serviceUnavailable)
            default:
                if path.hasPrefix("/api/fonts/file/") {
                    return await handleAPIFontFile(path: path)
                }
                if path.hasPrefix("/api/fonts/family/"), path.hasSuffix(".zip") {
                    return await handleAPIFontFamilyZip(path: path, query: query)
                }
                return .status(.notFound)
        }
    }

    private func handleAPIFontsFacesCSS() async throws -> ServerResponse {
        let basePrefix = site.basePath
        let css = try await reader.withConnection { conn -> String in
            let rows = try conn.query(
                "SELECT family_id, id, COALESCE(format, '') FROM apple_font_files ORDER BY family_id, file_name"
            )
            return
                try rows.map { row in
                    let familyID = try row.text(at: 0)
                    let id = try row.text(at: 1)
                    let format = (try row.text(at: 2)).lowercased()
                    let hint =
                        switch format {
                            case "ttf": #" format("truetype")"#
                            case "otf": #" format("opentype")"#
                            case "ttc": #" format("collection")"#
                            default: ""
                        }
                    return
                        #"@font-face { font-family: "apple-docs-\#(familyID)-\#(id)"; src: url("\#(basePrefix)/api/fonts/file/\#(id)")\#(hint); font-display: swap; }"#
                }
                .joined(separator: "\n")
        }
        return response(
            Array(css.utf8),
            contentType: "text/css; charset=utf-8",
            extraHeaders: [(.cacheControl, "public, max-age=3600")]
        )
    }

    private func handleAPIFontTextSVG(query: [String: String]) async -> ServerResponse {
        guard let fontID = nonEmpty(query["fontId"]) else {
            return .json(Array(#"{"error":"missing fontId"}"#.utf8), status: .badRequest)
        }
        let text = nonEmpty(query["text"]) ?? "AaBbCc 0123"
        let size = Double(query["size"].flatMap(Int.init) ?? 96)
        let dbPath = reader.databasePath
        let resourcesDir = reader.resourcesDirectory
        do {
            let conn = try SQLiteConnection(path: dbPath, options: .readOnly)
            defer { conn.close() }
            let svg = try await AssetRenderService.renderFontTextSVG(
                fontID: fontID,
                text: text,
                size: size,
                resourcesDirectory: resourcesDir,
                on: conn
            )
            return svgResponse(svg)
        } catch {
            return .status(.notFound)
        }
    }

    private func handleAPIFontFile(path: String) async -> ServerResponse {
        let encoded = String(path.dropFirst("/api/fonts/file/".count))
        guard let fontID = encoded.removingPercentEncoding, !fontID.isEmpty else { return .status(.notFound) }
        let resourcesDir = reader.resourcesDirectory
        do {
            let (bytes, mimeType, fileName) = try await reader.withConnection { conn -> ([UInt8], String, String) in
                let result = try AssetRenderService.readFontFile(
                    fontID: fontID,
                    resourcesDirectory: resourcesDir,
                    on: conn
                )
                let nameRow = try conn.queryOne(
                    "SELECT file_name FROM apple_font_files WHERE id = ? LIMIT 1",
                    bindings: [.text(fontID)]
                )
                return (result.bytes, result.mimeType, (try? nameRow?.optionalText(at: 0)) ?? "\(fontID).font")
            }
            let safeName = fileName.replacing("\"", with: "")
            return response(
                bytes,
                contentType: mimeType,
                extraHeaders: [
                    (.contentDisposition, #"attachment; filename="\#(safeName)""#),
                    (.cacheControl, "public, max-age=86400, must-revalidate")
                ]
            )
        } catch {
            return .status(.notFound)
        }
    }

    private func handleAPIFontFamilyZip(path: String, query: [String: String]) async -> ServerResponse {
        let raw = String(path.dropFirst("/api/fonts/family/".count).dropLast(".zip".count))
        guard let familyID = raw.removingPercentEncoding, !familyID.isEmpty else { return .status(.notFound) }
        let subset = (query["subset"] ?? "all").lowercased()
        let resourcesDir = reader.resourcesDirectory
        do {
            let entries: [StoreZIPBuilder.Entry] = try await reader.withConnection { conn in
                let rows = try conn.query(
                    """
                    SELECT file_name, file_path, is_variable, source
                    FROM apple_font_files WHERE family_id = ? ORDER BY file_name
                    """,
                    bindings: [.text(familyID)]
                )
                var seen: Set<String> = []
                var out: [StoreZIPBuilder.Entry] = []
                for row in rows {
                    let fileName = try row.text(at: 0)
                    let storedPath = try row.text(at: 1)
                    let isVariable = (try? row.integer(at: 2)) == 1
                    let source = (try? row.optionalText(at: 3)) ?? "remote"
                    let include: Bool =
                        switch subset {
                            case "variable": isVariable
                            case "static": !isVariable
                            case "remote": source == "remote"
                            case "system": source == "system"
                            default: true
                        }
                    guard include, seen.insert(fileName).inserted else { continue }
                    guard
                        let filePath = AssetRenderService.resolveFontFilePath(
                            storedPath: storedPath,
                            familyID: familyID,
                            fileName: fileName,
                            resourcesDirectory: resourcesDir
                        )
                    else { continue }
                    if let data = try? BoundedFileReader.readData(atPath: filePath, maxBytes: 64 * 1_048_576) {
                        out.append(StoreZIPBuilder.Entry(name: fileName, data: Array(data)))
                    }
                }
                return out
            }
            guard !entries.isEmpty else { return .status(.notFound) }
            let zipBytes = StoreZIPBuilder.build(entries)
            let suffix = subset == "all" ? "" : "-\(subset)"
            let safeFamily = familyID.replacing("\"", with: "")
            return response(
                zipBytes,
                contentType: "application/zip",
                extraHeaders: [
                    (.contentDisposition, #"attachment; filename="\#(safeFamily)\#(suffix).zip""#),
                    (.cacheControl, "public, max-age=86400, must-revalidate")
                ]
            )
        } catch {
            return .status(.internalServerError)
        }
    }
}
