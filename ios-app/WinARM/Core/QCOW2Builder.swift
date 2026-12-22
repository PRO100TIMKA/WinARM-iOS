import Foundation

/// Pure-Swift generator for QEMU-compatible sparse RAW and spec-compliant QCOW2 v3 disk images.
enum QCOW2Builder {
    private static let magic: UInt32 = 0x5146_49fb // "QFI\xfb"
    private static let version: UInt32 = 3
    private static let clusterBits: UInt32 = 16 // 64 KiB clusters
    private static let clusterSize: Int = 1 << 16
    private static let refcountOrder: UInt32 = 4 // 16-bit refcounts (2 bytes/entry)
    private static let headerLength: UInt32 = 104

    static func createSparseRAW(at url: URL, sizeBytes: UInt64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        try fh.truncate(atOffset: sizeBytes)
    }

    /// Creates an empty QCOW2 v3 image with valid L1 table, refcount table, and refcount block.
    /// Layout (64 KiB clusters):
    ///   Cluster 0 (0x00000): QCOW2 v3 header (104 bytes)
    ///   Cluster 1 (0x10000): Refcount table (entry 0 -> Cluster 2)
    ///   Cluster 2 (0x20000): Refcount block (clusters 0, 1, 2, 3..3+l1Clusters-1 marked refcount = 1)
    ///   Cluster 3 (0x30000): L1 table (all zeros = unallocated virtual disk)
    static func createEmptyQCOW2(at url: URL, virtualSizeBytes: UInt64) throws {
        let cluster = UInt64(clusterSize)
        let alignedSize = ((virtualSizeBytes + cluster - 1) / cluster) * cluster
        let l2EntriesPerCluster = cluster / 8 // 8192
        let bytesPerL1Entry = l2EntriesPerCluster * cluster // 512 MiB per L1 entry
        let l1SizeEntries = UInt32((alignedSize + bytesPerL1Entry - 1) / bytesPerL1Entry)
        let l1Bytes = UInt64(l1SizeEntries) * 8
        let l1Clusters = max(UInt64(1), (l1Bytes + cluster - 1) / cluster)

        let refcountTableOffset: UInt64 = cluster * 1
        let refcountBlockOffset: UInt64 = cluster * 2
        let l1TableOffset: UInt64 = cluster * 3
        let totalInitialClusters = 3 + l1Clusters

        guard totalInitialClusters <= cluster / 2 else {
            throw NSError(domain: "QCOW2Builder", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Виртуальный диск слишком велик для одного refcount-блока"
            ])
        }

        // Cluster 0: Header (104 bytes, big-endian)
        var header = Data(count: clusterSize)
        var offset = 0
        func putU32(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { header.replaceSubrange(offset..<(offset + 4), with: $0) }
            offset += 4
        }
        func putU64(_ v: UInt64) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { header.replaceSubrange(offset..<(offset + 8), with: $0) }
            offset += 8
        }

        putU32(magic)                  // 0: magic
        putU32(version)                // 4: version = 3
        putU64(0)                      // 8: backing_file_offset
        putU32(0)                      // 16: backing_file_size
        putU32(clusterBits)            // 20: cluster_bits = 16
        putU64(alignedSize)            // 24: size (virtual bytes)
        putU32(0)                      // 32: crypt_method = none
        putU32(l1SizeEntries)          // 36: l1_size
        putU64(l1TableOffset)          // 40: l1_table_offset
        putU64(refcountTableOffset)    // 48: refcount_table_offset
        putU32(1)                      // 56: refcount_table_clusters
        putU32(0)                      // 60: nb_snapshots
        putU64(0)                      // 64: snapshots_offset
        putU64(0)                      // 72: incompatible_features
        putU64(0)                      // 80: compatible_features
        putU64(0)                      // 88: autoclear_features
        putU32(refcountOrder)          // 96: refcount_order = 4 (16-bit)
        putU32(headerLength)           // 100: header_length = 104

        // Cluster 1: Refcount table (entry 0 points to Cluster 2)
        var refTable = Data(count: clusterSize)
        var rbOffBE = refcountBlockOffset.bigEndian
        withUnsafeBytes(of: &rbOffBE) { refTable.replaceSubrange(0..<8, with: $0) }

        // Cluster 2: Refcount block (16-bit big-endian refcount = 1 for all allocated metadata clusters)
        var refBlock = Data(count: clusterSize)
        var oneBE = UInt16(1).bigEndian
        for i in 0..<Int(totalInitialClusters) {
            withUnsafeBytes(of: &oneBE) { refBlock.replaceSubrange((i * 2)..<(i * 2 + 2), with: $0) }
        }

        // Clusters 3..: Empty L1 table
        let l1Table = Data(count: Int(l1Clusters) * clusterSize)

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        try fh.write(contentsOf: header)
        try fh.write(contentsOf: refTable)
        try fh.write(contentsOf: refBlock)
        try fh.write(contentsOf: l1Table)
    }
}
