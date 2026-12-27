import WebRTC

/// WebRTC's codecs, with H.264 offered at level 5.2. By itself WebRTC names level 3.1, which ends at 1280 by 720 pixels,
/// although the hardware does far more.
enum VideoCodecs {
    /// `codecs` with those first that show a screen best: H.264, which the Mac encodes in hardware, and then by how sharp
    /// text is at the same bitrate. None is left out.
    static func screenOrder(of codecs: [RTCRtpCodecCapability]) -> [RTCRtpCodecCapability] {
        let order = [kRTCVideoCodecH264Name, "AV1", "VP9", "VP8"]
        return order.flatMap { name in codecs.filter { $0.name == name } } + codecs.filter { !order.contains($0.name) }
    }

    fileprivate static func raisingLevels(of codecs: [RTCVideoCodecInfo]) -> [RTCVideoCodecInfo] {
        codecs.map { codec in
            guard codec.name == kRTCVideoCodecH264Name, let profile = codec.parameters["profile-level-id"] else { return codec }
            // The last of the three bytes is ten times the level.
            var parameters = codec.parameters
            parameters["profile-level-id"] = profile.dropLast(2) + "34"
            return RTCVideoCodecInfo(name: codec.name, parameters: parameters)
        }
    }
}

final class VideoEncoderFactory: NSObject, RTCVideoEncoderFactory {
    private let factory = RTCDefaultVideoEncoderFactory()

    func createEncoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoEncoder)? {
        factory.createEncoder(info)
    }

    func supportedCodecs() -> [RTCVideoCodecInfo] {
        VideoCodecs.raisingLevels(of: factory.supportedCodecs())
    }
}

final class VideoDecoderFactory: NSObject, RTCVideoDecoderFactory {
    private let factory = RTCDefaultVideoDecoderFactory()

    func createDecoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoDecoder)? {
        factory.createDecoder(info)
    }

    func supportedCodecs() -> [RTCVideoCodecInfo] {
        VideoCodecs.raisingLevels(of: factory.supportedCodecs())
    }
}
