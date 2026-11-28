import Foundation

/// T048 memory-only stage values. No destination path, revision commit or file authority.
nonisolated struct PageTransformCatalog: Codable, Sendable, Equatable {
    let sources: [PageMappingSource]
    init(sources: [PageMappingSource]) { self.sources = sources }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["sources"])
        try WorkerTransportCodec.refuseNulls(c)
        sources = try c.value([PageMappingSource].self, "sources")
        guard (1...8).contains(sources.count) else { throw OperationError(code: .resourceLimit) }
    }
}

nonisolated struct PageTransformOutput: Codable, Sendable, Equatable {
    let bytes: Data
    let mapping: PageMapping
    init(bytes: Data, mapping: PageMapping) { self.bytes = bytes; self.mapping = mapping }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["bytes", "mapping"])
        try WorkerTransportCodec.refuseNulls(c)
        bytes = try c.value(Data.self, "bytes"); mapping = try c.value(PageMapping.self, "mapping")
        guard !bytes.isEmpty, bytes.count <= WorkerTransportCodec.maximumWireBytes else {
            throw OperationError(code: .resourceLimit)
        }
        try mapping.validate()
    }
}

nonisolated struct PageTransformResult: Codable, Sendable, Equatable {
    let outputs: [PageTransformOutput]
    init(outputs: [PageTransformOutput]) { self.outputs = outputs }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["outputs"])
        try WorkerTransportCodec.refuseNulls(c)
        outputs = try c.value([PageTransformOutput].self, "outputs")
        guard (1...1_000).contains(outputs.count) else { throw OperationError(code: .resourceLimit) }
    }
}

/// Only declared source occurrences. Native handles and observations stay on the lane.
nonisolated struct PageTransformOccurrence: Sendable, Equatable {
    let source: Int
    let ordinal: Int
    let kind: PageMappingKind
}

nonisolated enum PageTransformAdmission {
    static func layout(_ request: FoundationStageRequest) throws -> [[PageTransformOccurrence]] {
        try WorkerTransportCodec.validate(request.transport)
        guard request.phase == .pageTransform, let catalog = request.pageTransform,
              case .pages(let command) = request.transport.operation.command,
              request.readerBookmarks == nil, request.readerRender == nil,
              request.transport.operation.outputIntent == nil, request.transport.operation.consentReceipt == nil,
              catalog.sources.count == request.transport.sources.count,
              (1...8).contains(catalog.sources.count) else { throw OperationError(code: .unsupportedContent) }
        #if DEBUG
        guard request.redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        var pages = Set<PageID>(), sessions = Set<SessionID>(), total = 0, bytes: Int64 = 0
        for (source, descriptor) in zip(catalog.sources, request.transport.sources) {
            try source.validate()
            guard source.binding == OperationSourceBinding(sessionID: descriptor.sessionID, revisionID: descriptor.revision.revisionID),
                  source.identity == descriptor.identity, source.selectedPageIDs == nil,
                  sessions.insert(source.binding.sessionID).inserted, pages.isDisjoint(with: source.pageIDs) else {
                throw OperationError(code: .revisionConflict)
            }
            pages.formUnion(source.pageIDs)
            try PageValueAdmission.add(source.pageIDs.count, to: &total, limit: 1_000)
            guard descriptor.byteCount > 0, descriptor.byteCount <= WorkerTransportCodec.maximumInputBytes - bytes else {
                throw OperationError(code: .resourceLimit)
            }
            bytes += descriptor.byteCount
        }
        guard catalog.sources[0].pageIDs == request.manifest.pageIDs else { throw OperationError(code: .revisionConflict) }
        try command.validate(primary: catalog.sources[0].binding, bindings: Set(catalog.sources.map(\.binding)))
        if let consent = request.consent {
            guard consent.request == request.transport.operation, consent.input == request.transport.sources[0].revision,
                  consent.action == .edit else { throw OperationError(code: .permissionDenied) }
        }
        func selected(_ selection: PageSelection, _ kind: PageMappingKind) throws -> [PageTransformOccurrence] {
            guard let i = catalog.sources.firstIndex(where: { $0.binding == selection.source }) else {
                throw OperationError(code: .revisionConflict)
            }
            let source = catalog.sources[i]
            try selection.validate(in: source)
            return try selection.range.pageIDs.map { id in
                guard let ordinal = source.pageIDs.firstIndex(of: id) else { throw OperationError(code: .revisionConflict) }
                return PageTransformOccurrence(source: i, ordinal: ordinal, kind: kind)
            }
        }
        let primary = catalog.sources[0]
        let retained = primary.pageIDs.indices.map { PageTransformOccurrence(source: 0, ordinal: $0, kind: .retained) }
        let result: [[PageTransformOccurrence]]
        switch command {
        case .reorder(let s):
            guard s.range.pageIDs.count == primary.pageIDs.count, Set(s.range.pageIDs) == Set(primary.pageIDs) else {
                throw OperationError(code: .revisionConflict)
            }
            result = [try selected(s, .retained)]
        case .insert(let sources, let at):
            guard at <= retained.count else { throw OperationError(code: .unsupportedContent) }
            let copies = try sources.flatMap { try selected($0, .inserted) }
            result = [Array(retained.prefix(at)) + copies + Array(retained.dropFirst(at))]
        case .replace(let s, let sources):
            let target = try selected(s, .retained).map(\.ordinal)
            let copies = try sources.flatMap { try selected($0, .replaced) }
            guard !target.isEmpty, zip(target, target.dropFirst()).allSatisfy({ $0.0 < $0.1 }), copies.count == target.count else {
                throw OperationError(code: .unsupportedContent)
            }
            var replaced = retained
            for (position, copy) in zip(target, copies) { replaced[position] = copy }
            result = [replaced]
        case .extract(let s): result = [try selected(s, .inserted)]
        case .split(let groups): result = try groups.map { try selected($0, .inserted) }
        case .merge(let sources): result = [try sources.flatMap { try selected($0, .inserted) }]
        case .delete(let s):
            let ordinals = try selected(s, .retained).map(\.ordinal)
            let removed = Set(ordinals)
            guard removed.count == ordinals.count else { throw OperationError(code: .unsupportedContent) }
            guard removed.count < retained.count else { throw OperationError(code: .unsupportedContent) }
            result = [retained.filter { !removed.contains($0.ordinal) }]
        case .rotate(let s, _), .crop(let s, _), .resize(let s, _):
            _ = try selected(s, .retained) // Validate every occurrence; author once per actual page.
            result = [retained]
        case .move: throw OperationError(code: .unsupportedContent)
        }
        var count = 0
        for group in result {
            guard !group.isEmpty else { throw OperationError(code: .unsupportedContent) }
            try PageValueAdmission.add(group.count, to: &count, limit: 1_000)
        }
        return result
    }

    static func validate(_ result: PageTransformResult, for request: FoundationStageRequest) throws {
        let layout = try layout(request)
        guard let catalog = request.pageTransform, result.outputs.count == layout.count else {
            throw OperationError(code: .verificationFailed)
        }
        var fresh = Set(catalog.sources.flatMap(\.pageIDs)), revisions = Set(catalog.sources.map { $0.binding.revisionID })
        for (output, group) in zip(result.outputs, layout) {
            let map = output.mapping
            try map.validate()
            guard !output.bytes.isEmpty, output.bytes.count <= WorkerTransportCodec.maximumWireBytes,
                  map.rows.count == group.count, map.destination.sessionID == catalog.sources[0].binding.sessionID,
                  map.destination.baseRevisionID == catalog.sources[0].binding.revisionID,
                  revisions.insert(map.destination.newRevisionID).inserted else { throw OperationError(code: .verificationFailed) }
            var selected: [Int: [PageID]] = [:]
            for (row, occurrence) in zip(map.rows, group) {
                let source = catalog.sources[occurrence.source], id = source.pageIDs[occurrence.ordinal]
                guard row.kind == occurrence.kind, row.source == source.binding, row.sourceHash == source.identity.contentHash,
                      row.sourcePageID == id else { throw OperationError(code: .verificationFailed) }
                if row.kind == .retained {
                    guard row.sourceOrdinal == occurrence.ordinal, row.destinationPageID == id else {
                        throw OperationError(code: .verificationFailed)
                    }
                } else {
                    guard row.selectionIndex == selected[occurrence.source, default: []].count,
                          fresh.insert(row.destinationPageID).inserted else { throw OperationError(code: .verificationFailed) }
                    selected[occurrence.source, default: []].append(id)
                }
            }
            let expected = catalog.sources.enumerated().map { i, s in
                PageMappingSource(binding: s.binding, identity: s.identity, pageIDs: s.pageIDs, selectedPageIDs: selected[i])
            }
            try map.validate(sources: expected)
        }
        guard try JSONEncoder().encode(result).count <= WorkerTransportCodec.maximumWireBytes else {
            throw OperationError(code: .resourceLimit)
        }
    }
}
