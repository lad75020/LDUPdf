// T003 source-only recipe. No entry point, execution, app target or network access.
// Paste all four Swift files into one Xcode RunCodeSnippet, followed by the README invocation.
import Foundation
import CryptoKit
import Darwin

nonisolated public enum SyntheticCorpus {
    /// The existing root directory is the entire output authority. Never replaces an output.
    /// Synchronous developer tooling; invoke on a dedicated Xcode snippet, not an app UI path.
    public static func generate(at root: URL) throws {
        let fonts = try CorpusNative.Fonts.load() // Fail before writing if required fonts are absent.
        let recipes = try CorpusRecipes.all(fonts: fonts)
        let representatives = recipes.filter { $0.category == "representative" }
        guard representatives.count == 100,
              representatives.allSatisfy({ (1...100).contains($0.pageCount) }),
              recipes.filter({ $0.category == "stress" }).map(\.pageCount) == [1_000],
              Set(recipes.map(\.id)).count == recipes.count,
              Set(recipes.map(\.path)).count == recipes.count else {
            throw CorpusError.invalidRecipe("Duplicate recipe or incorrect representative/stress counts")
        }

        let store = try CorpusStore(root: root)
        defer { store.release() }
        let previousBytes = try store.read("native-manifest.json", limit: 16 * 1_024 * 1_024)
        let previous: CorpusManifest?
        if let previousBytes {
            previous = try JSONDecoder().decode(CorpusManifest.self, from: previousBytes)
            guard previous?.schemaVersion == 1, previous?.recipeVersion == CorpusManifest.version,
                  Set(previous?.fixtures.map(\.id) ?? []) == Set(recipes.map(\.id)),
                  previous?.fixtures.count == recipes.count else {
                throw CorpusError.collision("manifest.json: foreign/changed recipe; choose a fresh root")
            }
        } else {
            previous = nil
        }

        var entries: [CorpusFixture] = []
        for recipe in recipes {
            let old = previous?.fixtures.first { $0.id == recipe.id }
            if !recipe.properties.deterministic,
               let existing = try store.read(recipe.path), let old {
                // Core Graphics output may contain nondeterministic object/font data. Reuse only
                // bytes attested by this exact recipe's existing manifest; never bless an orphan.
                guard old.matches(recipe), old.sha256 == corpusSHA256(existing) else {
                    throw CorpusError.collision(recipe.path)
                }
                try recipe.inspect(existing)
                entries.append(old)
                continue
            }
            let bytes = try recipe.make()
            try recipe.inspect(bytes)
            try store.publish(bytes, at: recipe.path)
            entries.append(recipe.fixture(hash: corpusSHA256(bytes)))
        }
        let manifest = CorpusManifest(fixtures: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var bytes = try encoder.encode(manifest)
        bytes.append(0x0A)
        // Publication is per file and collision-safe. The manifest is published last, never edited.
        try store.publish(bytes, at: "native-manifest.json")
    }
}

nonisolated enum CorpusError: Error, CustomStringConvertible {
    case invalidRecipe(String), missingFont(String), invalidOutput(String), collision(String)
    case filesystem(String, Int32)

    var description: String {
        switch self {
        case .invalidRecipe(let s): return "Invalid synthetic recipe: \(s)"
        case .missingFont(let s): return "Required native font/glyphs unavailable: \(s)"
        case .invalidOutput(let s): return "Generated fixture failed producer sanity check: \(s)"
        case .collision(let s): return "Refusing differing or unowned existing output: \(s)"
        case .filesystem(let s, let code): return "Corpus filesystem operation failed (\(code)): \(s)"
        }
    }
}

nonisolated func corpusSHA256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

nonisolated struct CorpusFont: Codable, Equatable {
    let postScriptName: String
    let role: String
    let embedding: String
}

nonisolated struct CorpusGeometry: Codable, Equatable {
    let mediaBox: [Double]
    let cropBox: [Double]
    let rotation: Int

    init(_ width: Double = 612, _ height: Double = 792, x: Double = 0, y: Double = 0,
         crop: [Double]? = nil, rotation: Int = 0) {
        mediaBox = [x, y, x + width, y + height]
        cropBox = crop ?? mediaBox
        self.rotation = rotation
    }
}

nonisolated struct CorpusText: Codable, Equatable {
    let token: String
    let page: Int // One-based; zero is a non-page object or previous revision.
    let source: String // extractable, ocr, hidden, annotation, attachment, metadata, previousRevision
    let language: String
    let match: String

    init(_ token: String, page: Int = 1, source: String = "extractable", language: String = "en",
         match: String = "contains") {
        self.token = token
        self.page = page
        self.source = source
        self.language = language
        self.match = match
    }
}

nonisolated struct CorpusProperties: Codable, Equatable {
    let documentClass: String
    let recipe: String
    let generator: String
    let deterministic: Bool
    let features: [String]
    let fonts: [CorpusFont]
    let geometry: [CorpusGeometry] // Per page, or one repeated geometry if geometryRepeats is true.
    let geometryRepeats: Bool
    let structures: [String: String]
    let preservationRules: [String]
    let limitations: [String]

    init(documentClass: String, recipe: String, generator: String = "raw-pdf-v1",
         deterministic: Bool = true, features: [String], fonts: [CorpusFont] = [],
         geometry: [CorpusGeometry] = [CorpusGeometry()], geometryRepeats: Bool = true,
         structures: [String: String] = [:], limitations: [String] = []) {
        self.documentClass = documentClass
        self.recipe = recipe
        self.generator = generator
        self.deterministic = deterministic
        self.features = features
        self.fonts = fonts
        self.geometry = geometry
        self.geometryRepeats = geometryRepeats
        self.structures = structures
        self.preservationRules = [
            "Ordinary save/edit: independently compare page order, boxes, rotation, text, images, annotations, field values, links and metadata; disclose any losses.",
            "Redaction: fresh masked image-only reconstruction; no source text, fonts, objects, history, attachments, layers, metadata or automatic OCR may survive.",
            "Keep source bytes unchanged. Fixture expectations describe inputs, not acceptance evidence for an application operation."
        ]
        self.limitations = limitations
    }
}

nonisolated struct CorpusFixture: Codable, Equatable {
    let id: String
    let path: String
    let sha256: String
    let category: String
    let pageCount: Int
    let expectedProperties: CorpusProperties
    let expectedText: [CorpusText]
    let expectedOutcome: String

    func matches(_ recipe: CorpusRecipe) -> Bool {
        id == recipe.id && path == recipe.path && category == recipe.category &&
        pageCount == recipe.pageCount && expectedProperties == recipe.properties &&
        expectedText == recipe.text && expectedOutcome == recipe.outcome
    }
}

nonisolated struct CorpusManifest: Codable {
    static let version = "synthetic-corpus-native-v1"
    let schemaVersion: Int
    let recipeVersion: String
    let provenance: String
    let validationStatus: String
    let unfinishedCoverage: [String]
    let fixtures: [CorpusFixture]

    init(fixtures: [CorpusFixture]) {
        schemaVersion = 1
        recipeVersion = Self.version
        provenance = "Synthetic content only; no source documents, credentials, downloaded resources or network calls."
        validationStatus = "Producer sanity checks only. Parent must compile, execute, independently inspect/render and approve. T003 is not closed by source delivery."
        unfinishedCoverage = [
            "Real certificate-signed PDF with verifiable synthetic test certificate, trust/validity evidence and known edit invalidation expectations. No signature dictionary is fabricated here.",
            "Encrypted PDFs: qualified user/owner roles, correct/wrong-password and permission matrix; parent development-only tooling must create and independently verify them without storing secrets in this manifest.",
            "DOCX/XLSX/PPTX supported and hostile package fixtures, cached formula cases, external relationships, macros, traversal and expansion-limit cases; parent development-only tooling owns these.",
            "Independent parser/extractor/render and embedded-font qualification, OCR per-language recall, macOS 27/Swift 6 strict compilation and runtime evidence remain unexecuted. Fonts present does not certify an OCR language.",
            "Font substitution/missing-font, oversized/decompression-limit, signed-worker and resource/cancellation acceptance require additional parent-controlled cases."
        ]
        self.fixtures = fixtures
    }
}

nonisolated struct CorpusRecipe {
    let id: String
    let path: String
    let category: String
    let pageCount: Int
    let properties: CorpusProperties
    let text: [CorpusText]
    let outcome: String
    let make: () throws -> Data
    let inspect: (Data) throws -> Void

    init(id: String, path: String, category: String = "representative", pageCount: Int,
         properties: CorpusProperties, text: [CorpusText], outcome: String = "opens",
         inspect: @escaping (Data) throws -> Void = { _ in }, make: @escaping () throws -> Data) {
        self.id = id
        self.path = path
        self.category = category
        self.pageCount = pageCount
        self.properties = properties
        self.text = text
        self.outcome = outcome
        self.make = make
        self.inspect = inspect
    }

    func fixture(hash: String) -> CorpusFixture {
        CorpusFixture(id: id, path: path, sha256: hash, category: category, pageCount: pageCount,
                      expectedProperties: properties, expectedText: text, expectedOutcome: outcome)
    }
}

/// Directory-descriptor-relative I/O prevents traversal and symlink escapes, including ancestors.
/// Darwin here supplies macOS filesystem primitives only, not a dependency/tool/child process.
/// The root must already exist. Files are staged beneath their destination and renamed exclusively.
nonisolated final class CorpusStore {
    private var rootFD: Int32
    private var lockHeld = false

    init(root: URL) throws {
        guard root.isFileURL, root.query == nil, root.fragment == nil,
              root.path.hasPrefix("/"), root.path != "/" else {
            throw CorpusError.invalidRecipe("Supply an existing absolute file directory")
        }
        let parts = root.path.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains("."), !parts.contains(".."),
              parts.allSatisfy({ !$0.utf8.contains(0) }) else {
            throw CorpusError.invalidRecipe("Root cannot contain dot/NUL components or name the filesystem root")
        }
        var descriptor = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw CorpusError.filesystem("open root", errno) }
        do {
            for part in parts {
                let next = part.withCString {
                    Darwin.openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard next >= 0 else { throw CorpusError.filesystem("open root component", errno) }
                Darwin.close(descriptor)
                descriptor = next
            }
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        rootFD = descriptor
        let lock = Darwin.openat(rootFD, ".synthetic-corpus.lock",
                                 O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard lock >= 0 else {
            let code = errno
            Darwin.close(rootFD)
            rootFD = -1
            throw CorpusError.filesystem("exclusive .synthetic-corpus.lock (do not run concurrently)", code)
        }
        Darwin.close(lock)
        lockHeld = true
    }

    func release() {
        guard rootFD >= 0 else { return }
        if lockHeld { _ = Darwin.unlinkat(rootFD, ".synthetic-corpus.lock", 0) }
        lockHeld = false
        Darwin.close(rootFD)
        rootFD = -1
    }

    private func parent(_ relative: String, create: Bool) throws -> (Int32, String) {
        let components = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.allSatisfy({ component in
            !component.isEmpty && component != "." && component != ".." &&
            component.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) ||
                $0 == 45 || $0 == 46 || $0 == 95 }
        }), let leaf = components.last else { throw CorpusError.invalidRecipe("Unsafe relative path") }
        var fd = Darwin.dup(rootFD)
        guard fd >= 0 else { throw CorpusError.filesystem("dup root", errno) }
        do {
            for part in components.dropLast() {
                if create {
                    let result = part.withCString { Darwin.mkdirat(fd, $0, mode_t(0o755)) }
                    guard result == 0 || errno == EEXIST else {
                        throw CorpusError.filesystem("mkdir fixture directory", errno)
                    }
                }
                let next = part.withCString {
                    Darwin.openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                if next < 0 {
                    let code = errno
                    if !create && code == ENOENT { Darwin.close(fd); return (-1, leaf) }
                    throw CorpusError.filesystem("open fixture directory", code)
                }
                Darwin.close(fd)
                fd = next
            }
            return (fd, leaf)
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    func read(_ relative: String, limit: Int = 256 * 1_024 * 1_024) throws -> Data? {
        let (dir, leaf) = try parent(relative, create: false)
        guard dir >= 0 else { return nil }
        defer { Darwin.close(dir) }
        return try read(leaf, directory: dir, limit: limit)
    }

    private func read(_ leaf: String, directory: Int32, limit: Int) throws -> Data? {
        let fd = leaf.withCString {
            Darwin.openat(directory, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw CorpusError.filesystem("read \(leaf)", errno)
        }
        defer { Darwin.close(fd) }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_size >= 0, info.st_size <= off_t(limit) else {
            throw CorpusError.collision("\(leaf): nonregular or oversized existing file")
        }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw CorpusError.filesystem("read \(leaf)", errno)
            }
            if count == 0 { break }
            guard result.count <= limit - count else { throw CorpusError.collision("\(leaf): grew during read") }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }

    func publish(_ bytes: Data, at relative: String) throws {
        let (dir, leaf) = try parent(relative, create: true)
        defer { Darwin.close(dir) }
        if let existing = try read(leaf, directory: dir, limit: 256 * 1_024 * 1_024) {
            guard existing == bytes else { throw CorpusError.collision(relative) }
            return
        }
        let temporary = ".synthetic-\(UUID().uuidString.lowercased()).tmp"
        let fd = temporary.withCString {
            Darwin.openat(dir, $0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o644))
        }
        guard fd >= 0 else { throw CorpusError.filesystem("stage \(relative)", errno) }
        defer { _ = temporary.withCString { Darwin.unlinkat(dir, $0, 0) } }
        do {
            try bytes.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let count = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw CorpusError.filesystem("write \(relative)", errno) }
                    offset += count
                }
            }
            guard Darwin.fsync(fd) == 0 else { throw CorpusError.filesystem("sync \(relative)", errno) }
        } catch {
            Darwin.close(fd)
            throw error
        }
        Darwin.close(fd)
        let renamed = temporary.withCString { source in
            leaf.withCString { target in Darwin.renameatx_np(dir, source, dir, target, UInt32(RENAME_EXCL)) }
        }
        if renamed != 0 {
            let code = errno
            if code == EEXIST, let existing = try read(leaf, directory: dir, limit: 256 * 1_024 * 1_024),
               existing == bytes { return }
            throw CorpusError.filesystem("exclusive publish \(relative)", code)
        }
        guard Darwin.fsync(dir) == 0 else { throw CorpusError.filesystem("sync directory", errno) }
    }
}
