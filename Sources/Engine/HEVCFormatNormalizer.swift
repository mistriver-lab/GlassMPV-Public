import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// 将 hev1 / avc3 等非苹果默认描述重写为 VideoToolbox 可直接硬解的 hvc1 / avc1 FormatDescription
enum HEVCFormatNormalizer {
    private static let safeColorExtensionKeys: [String] = [
        kCMFormatDescriptionExtension_ColorPrimaries as String,
        kCMFormatDescriptionExtension_TransferFunction as String,
        kCMFormatDescriptionExtension_YCbCrMatrix as String,
        kCMFormatDescriptionExtension_FullRangeVideo as String,
        kCMFormatDescriptionExtension_PixelAspectRatio as String,
        kCMFormatDescriptionExtension_CleanAperture as String,
        kCMFormatDescriptionExtension_BitsPerComponent as String,
        kCMFormatDescriptionExtension_MasteringDisplayColorVolume as String,
        kCMFormatDescriptionExtension_ContentLightLevelInfo as String,
        kCMFormatDescriptionExtension_AmbientViewingEnvironment as String,
        kCMFormatDescriptionExtension_ChromaLocationTopField as String,
        kCMFormatDescriptionExtension_ChromaLocationBottomField as String
    ]

    static func isDolbyVision(subType: FourCharCode, atoms: [String: Any]?) -> Bool {
        let dvCodecs: Set<FourCharCode> = [
            fourCCCode("dvh1"),
            fourCCCode("dvhe"),
            fourCCCode("dva1"),
            fourCCCode("dvav"),
            fourCCCode("dav1")
        ]
        if dvCodecs.contains(subType) {
            return true
        }
        guard let atoms else { return false }
        return atoms["dvcC"] != nil || atoms["dvvC"] != nil || atoms["dvwC"] != nil
    }

    static func fourCCCode(_ string: String) -> FourCharCode {
        let bytes = Array(string.utf8.prefix(4))
        var result: FourCharCode = 0
        for index in 0..<4 {
            let b: UInt8 = index < bytes.count ? bytes[index] : 0x20
            result = (result << 8) | FourCharCode(b)
        }
        return result
    }

    static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        let chars = bytes.map { byte -> Character in
            (32...126).contains(byte) ? Character(UnicodeScalar(byte)) : "?"
        }
        return String(chars).trimmingCharacters(in: .whitespaces)
    }

    static func describeFormat(_ desc: CMFormatDescription) -> String {
        let subType = CMFormatDescriptionGetMediaSubType(desc)
        let dims = CMVideoFormatDescriptionGetDimensions(desc)
        let exts = CMFormatDescriptionGetExtensions(desc) as? [String: Any]
        let atoms = exts?[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any]
        let atomKeys = atoms.map { Array($0.keys).sorted().joined(separator: ",") } ?? "none"
        let hvccLen = (atoms?["hvcC"] as? Data)?.count ?? 0
        let transfer = exts?[kCMFormatDescriptionExtension_TransferFunction as String] as? String ?? "none"
        let isDV = isDolbyVision(subType: subType, atoms: atoms)
        return "fourCC=\(fourCCString(subType)), dims=\(dims.width)x\(dims.height), dv=\(isDV), transfer=\(transfer), atoms=[\(atomKeys)], hvcC=\(hvccLen)B"
    }

    static func parseHEVCParameterSets(fromHVCC data: Data) -> (nalLengthSize: Int32, parameterSets: [Data])? {
        let bytes = [UInt8](data)
        guard bytes.count >= 23 else { return nil }
        let nalLengthSize = Int32((bytes[21] & 0x03) + 1)
        guard nalLengthSize == 1 || nalLengthSize == 2 || nalLengthSize == 4 else { return nil }
        let numArrays = Int(bytes[22])
        var offset = 23
        var parameterSets: [Data] = []

        for _ in 0..<numArrays {
            guard offset + 3 <= bytes.count else { return nil }
            let arrayNalType = bytes[offset] & 0x3F
            offset += 1
            let numNalus = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            offset += 2
            for _ in 0..<numNalus {
                guard offset + 2 <= bytes.count else { return nil }
                let naluLength = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
                offset += 2
                guard naluLength > 0, naluLength <= bytes.count - offset else { return nil }
                let nalu = Array(bytes[offset..<(offset + naluLength)])
                offset += naluLength
                let naluType = (nalu[0] >> 1) & 0x3F
                if (32...34).contains(naluType) || (32...34).contains(arrayNalType) {
                    parameterSets.append(Data(nalu))
                }
            }
        }

        guard !parameterSets.isEmpty else { return nil }
        return (nalLengthSize: nalLengthSize, parameterSets: parameterSets)
    }

    static func extractHEVCParameterSets(fromLengthPrefixed data: Data, nalLengthSize: Int = 4) -> [Data] {
        guard nalLengthSize == 1 || nalLengthSize == 2 || nalLengthSize == 4 else { return [] }
        let bytes = [UInt8](data)
        var offset = 0
        var seen = Set<Data>()
        var result: [Data] = []

        while offset + nalLengthSize <= bytes.count {
            var length = 0
            for index in 0..<nalLengthSize {
                length = (length << 8) | Int(bytes[offset + index])
            }
            offset += nalLengthSize
            guard length > 0, length <= bytes.count - offset else { break }
            let naluSlice = bytes[offset..<(offset + length)]
            let nalType = (naluSlice[naluSlice.startIndex] >> 1) & 0x3F
            if nalType == 32 || nalType == 33 || nalType == 34 {
                let naluData = Data(naluSlice)
                if seen.insert(naluData).inserted {
                    result.append(naluData)
                }
            }
            offset += length
        }
        return result
    }

    static func copyLeadingData(from sample: CMSampleBuffer, maxBytes: Int = 512 * 1024) -> Data? {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let totalLength = CMBlockBufferGetDataLength(blockBuffer)
        let copyLength = min(totalLength, maxBytes)
        guard copyLength > 0 else { return nil }

        var data = Data(count: copyLength)
        let status = data.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else {
                return OSStatus(-12701)
            }
            return CMBlockBufferCopyDataBytes(
                blockBuffer,
                atOffset: 0,
                dataLength: copyLength,
                destination: baseAddress
            )
        }
        return status == kCMBlockBufferNoErr ? data : nil
    }

    static func makeNormalizedFormatDescriptionCandidates(
        from rawDesc: CMVideoFormatDescription,
        fallbackSampleData: Data? = nil
    ) -> [(strategy: String, description: CMVideoFormatDescription)] {
        var candidates: [(strategy: String, description: CMVideoFormatDescription)] = []
        let subType = CMFormatDescriptionGetMediaSubType(rawDesc)
        let dims = CMVideoFormatDescriptionGetDimensions(rawDesc)
        let rawExtensions = CMFormatDescriptionGetExtensions(rawDesc) as? [String: Any]
        let atoms = rawExtensions?[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any]

        var safeColorExtensions: [String: Any] = [:]
        if let rawExtensions {
            for key in safeColorExtensionKeys {
                if let value = rawExtensions[key] {
                    safeColorExtensions[key] = value
                }
            }
        }

        let isDV = isDolbyVision(subType: subType, atoms: atoms)
        let isHEVCBase = (subType == fourCCCode("hev1")
            || subType == fourCCCode("hvc1")
            || subType == fourCCCode("dvh1")
            || subType == fourCCCode("dvhe")
            || atoms?["hvcC"] != nil)

        var dvCandidates: [(strategy: String, description: CMVideoFormatDescription)] = []
        if isDV && isHEVCBase, let atoms {
            var dvAtoms: [String: Any] = [:]
            for key in ["hvcC", "dvcC", "dvvC", "dvwC", "hvcE", "lhvC"] {
                if let val = atoms[key] {
                    dvAtoms[key] = val
                }
            }
            if !dvAtoms.isEmpty {
                var dvExt = safeColorExtensions
                dvExt[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] = dvAtoms
                var dvh1Desc: CMVideoFormatDescription?
                let dvStatus = CMVideoFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    codecType: fourCCCode("dvh1"),
                    width: dims.width,
                    height: dims.height,
                    extensions: dvExt as CFDictionary,
                    formatDescriptionOut: &dvh1Desc
                )
                if dvStatus == noErr, let dvh1Desc {
                    if subType == fourCCCode("dvh1") {
                        dvCandidates.append((strategy: "dvh1-clean", description: dvh1Desc))
                    } else {
                        dvCandidates.append((strategy: "dvhe-to-dvh1", description: dvh1Desc))
                    }
                }
            }
        }

        var hevcFallbackCandidates: [(strategy: String, description: CMVideoFormatDescription)] = []
        var parsedHVCC: (nalLengthSize: Int32, parameterSets: [Data])?
        if let hvcCData = atoms?["hvcC"] as? Data, !hvcCData.isEmpty {
            parsedHVCC = parseHEVCParameterSets(fromHVCC: hvcCData)

            var cleanExt = safeColorExtensions
            cleanExt[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] = ["hvcC": hvcCData]
            var hvc1Desc: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                codecType: kCMVideoCodecType_HEVC,
                width: dims.width,
                height: dims.height,
                extensions: cleanExt as CFDictionary,
                formatDescriptionOut: &hvc1Desc
            )
            if status == noErr, let hvc1Desc {
                hevcFallbackCandidates.append((strategy: "hvcC-to-hvc1", description: hvc1Desc))
            }

            if let parsed = parsedHVCC,
               let paramDesc = createHEVCDescription(
                   parameterSets: parsed.parameterSets,
                   nalLengthSize: parsed.nalLengthSize,
                   extensions: safeColorExtensions
               ) {
                hevcFallbackCandidates.append((strategy: "hvcc-param-sets", description: paramDesc))
            }
        }

        if isHEVCBase, let sampleData = fallbackSampleData, !sampleData.isEmpty {
            let nalLen = Int(parsedHVCC?.nalLengthSize ?? 4)
            let inbandSets = extractHEVCParameterSets(fromLengthPrefixed: sampleData, nalLengthSize: nalLen)
            if inbandSets.count >= 2,
               let inbandDesc = createHEVCDescription(
                   parameterSets: inbandSets,
                   nalLengthSize: Int32(nalLen),
                   extensions: safeColorExtensions
               ) {
                hevcFallbackCandidates.append((strategy: "inband-param-sets", description: inbandDesc))
            }
        }

        if isDV && isHEVCBase {
            if subType == fourCCCode("dvh1") {
                candidates.append((strategy: "passthrough", description: rawDesc))
                candidates.append(contentsOf: dvCandidates)
            } else {
                candidates.append(contentsOf: dvCandidates)
                candidates.append((strategy: "passthrough", description: rawDesc))
            }
            candidates.append(contentsOf: hevcFallbackCandidates)
            return candidates
        }

        candidates.append(contentsOf: hevcFallbackCandidates)

        if subType == fourCCCode("av01") || subType == fourCCCode("dav1") {
            candidates.append((strategy: "passthrough", description: rawDesc))
            return candidates
        }

        if subType == fourCCCode("avc3"),
           let avcCData = atoms?["avcC"] as? Data,
           !avcCData.isEmpty {
            var cleanExt = safeColorExtensions
            cleanExt[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] = ["avcC": avcCData]
            var avc1Desc: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                codecType: kCMVideoCodecType_H264,
                width: dims.width,
                height: dims.height,
                extensions: cleanExt as CFDictionary,
                formatDescriptionOut: &avc1Desc
            )
            if status == noErr, let avc1Desc {
                candidates.append((strategy: "avcC-to-avc1", description: avc1Desc))
            }
        }

        candidates.append((strategy: "passthrough", description: rawDesc))
        return candidates
    }

    static func rewriteSampleBuffer(
        _ sample: CMSampleBuffer,
        with formatDescription: CMFormatDescription
    ) -> CMSampleBuffer? {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let sampleCount = CMSampleBufferGetNumSamples(sample)
        guard sampleCount >= 1 else { return nil }

        var timingCount: CMItemCount = 0
        let timingQueryStatus = CMSampleBufferGetSampleTimingInfoArray(
            sample,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &timingCount
        )
        var timingArray: [CMSampleTimingInfo]
        if timingQueryStatus == noErr && timingCount > 0 {
            timingArray = [CMSampleTimingInfo](
                repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
                count: Int(timingCount)
            )
            let fillStatus = timingArray.withUnsafeMutableBufferPointer { buf in
                CMSampleBufferGetSampleTimingInfoArray(
                    sample,
                    entryCount: timingCount,
                    arrayToFill: buf.baseAddress,
                    entriesNeededOut: &timingCount
                )
            }
            if fillStatus != noErr {
                timingArray = [
                    CMSampleTimingInfo(
                        duration: CMSampleBufferGetDuration(sample),
                        presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
                        decodeTimeStamp: CMSampleBufferGetDecodeTimeStamp(sample)
                    )
                ]
            }
        } else {
            timingArray = [
                CMSampleTimingInfo(
                    duration: CMSampleBufferGetDuration(sample),
                    presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
                    decodeTimeStamp: CMSampleBufferGetDecodeTimeStamp(sample)
                )
            ]
        }

        var sizeCount: CMItemCount = 0
        let sizeQueryStatus = CMSampleBufferGetSampleSizeArray(
            sample,
            entryCount: 0,
            arrayToFill: nil,
            entriesNeededOut: &sizeCount
        )
        var sizeArray: [Int] = []
        if sizeQueryStatus == noErr && sizeCount > 0 {
            var filledSizes = [Int](repeating: 0, count: Int(sizeCount))
            let fillSizeStatus = filledSizes.withUnsafeMutableBufferPointer { buf in
                CMSampleBufferGetSampleSizeArray(
                    sample,
                    entryCount: sizeCount,
                    arrayToFill: buf.baseAddress,
                    entriesNeededOut: &sizeCount
                )
            }
            if fillSizeStatus == noErr {
                sizeArray = filledSizes
            }
        } else if sampleCount == 1 {
            let singleSize = CMSampleBufferGetSampleSize(sample, at: 0)
            if singleSize > 0 {
                sizeArray = [singleSize]
            } else {
                let blockLen = CMBlockBufferGetDataLength(dataBuffer)
                if blockLen > 0 {
                    sizeArray = [blockLen]
                }
            }
        }

        return timingArray.withUnsafeBufferPointer { timingPtr in
            if sizeArray.isEmpty {
                var outSample: CMSampleBuffer?
                let status = CMSampleBufferCreateReady(
                    allocator: kCFAllocatorDefault,
                    dataBuffer: dataBuffer,
                    formatDescription: formatDescription,
                    sampleCount: sampleCount,
                    sampleTimingEntryCount: timingArray.count,
                    sampleTimingArray: timingPtr.baseAddress,
                    sampleSizeEntryCount: 0,
                    sampleSizeArray: nil,
                    sampleBufferOut: &outSample
                )
                return status == noErr ? outSample : nil
            } else {
                return sizeArray.withUnsafeBufferPointer { sizePtr in
                    var outSample: CMSampleBuffer?
                    let status = CMSampleBufferCreateReady(
                        allocator: kCFAllocatorDefault,
                        dataBuffer: dataBuffer,
                        formatDescription: formatDescription,
                        sampleCount: sampleCount,
                        sampleTimingEntryCount: timingArray.count,
                        sampleTimingArray: timingPtr.baseAddress,
                        sampleSizeEntryCount: sizeArray.count,
                        sampleSizeArray: sizePtr.baseAddress,
                        sampleBufferOut: &outSample
                    )
                    return status == noErr ? outSample : nil
                }
            }
        }
    }

    private static func createHEVCDescription(
        parameterSets: [Data],
        nalLengthSize: Int32,
        extensions: [String: Any]
    ) -> CMVideoFormatDescription? {
        let nonEmptySets = parameterSets.filter { !$0.isEmpty }
        let totalBytes = nonEmptySets.reduce(0) { $0 + $1.count }
        guard !nonEmptySets.isEmpty, totalBytes > 0 else { return nil }

        let flatBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: totalBytes)
        defer { flatBuffer.deallocate() }

        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        pointers.reserveCapacity(nonEmptySets.count)
        sizes.reserveCapacity(nonEmptySets.count)

        var offset = 0
        for ps in nonEmptySets {
            ps.withUnsafeBytes { rawBuffer in
                guard let src = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                flatBuffer.advanced(by: offset).initialize(from: src, count: ps.count)
            }
            pointers.append(UnsafePointer(flatBuffer.advanced(by: offset)))
            sizes.append(ps.count)
            offset += ps.count
        }

        func invokeCreate(withExtensions extDict: CFDictionary?) -> CMVideoFormatDescription? {
            var outDesc: CMVideoFormatDescription?
            let status = pointers.withUnsafeBufferPointer { ptrBuf in
                sizes.withUnsafeBufferPointer { sizeBuf in
                    CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: pointers.count,
                        parameterSetPointers: ptrBuf.baseAddress!,
                        parameterSetSizes: sizeBuf.baseAddress!,
                        nalUnitHeaderLength: nalLengthSize,
                        extensions: extDict,
                        formatDescriptionOut: &outDesc
                    )
                }
            }
            return status == noErr ? outDesc : nil
        }

        if !extensions.isEmpty, let withExt = invokeCreate(withExtensions: extensions as CFDictionary) {
            return withExt
        }
        return invokeCreate(withExtensions: nil)
    }
}

