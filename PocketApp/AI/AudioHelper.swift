import AVFoundation
import Foundation

struct PcmAudio {
    let pcm16Mono: Data
    let sampleRate: Int
}

enum AudioHelper {
    static func wrapPcmAsWav(_ pcm: Data, sampleRate: Int = 16000, channels: Int = 1, bits: Int = 16) -> Data {
        let byteRate = UInt32(sampleRate * channels * (bits / 8))
        let blockAlign = UInt16(channels * (bits / 8))
        let dataSize = UInt32(pcm.count)
        let riffSize = UInt32(36 + pcm.count)

        var out = Data(capacity: 44 + pcm.count)
        out.append("RIFF".data(using: .ascii)!)
        out.append(contentsOf: withUnsafeBytes(of: riffSize.littleEndian) { Array($0) })
        out.append("WAVE".data(using: .ascii)!)
        out.append("fmt ".data(using: .ascii)!)
        out.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        out.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        out.append(contentsOf: withUnsafeBytes(of: UInt16(channels).littleEndian) { Array($0) })
        out.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) })
        out.append(contentsOf: withUnsafeBytes(of: byteRate.littleEndian) { Array($0) })
        out.append(contentsOf: withUnsafeBytes(of: blockAlign.littleEndian) { Array($0) })
        out.append(contentsOf: withUnsafeBytes(of: UInt16(bits).littleEndian) { Array($0) })
        out.append("data".data(using: .ascii)!)
        out.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })
        out.append(pcm)
        return out
    }

    static func resamplePcm16Mono(_ pcm: Data, srcRate: Int, dstRate: Int) -> Data {
        guard srcRate != dstRate, pcm.count >= 4 else { return pcm }
        let srcCount = pcm.count / 2
        let dstCount = max(1, Int((Int64(srcCount) * Int64(dstRate)) / Int64(srcRate)))
        var out = Data(count: dstCount * 2)
        let ratio = Double(srcRate) / Double(dstRate)

        pcm.withUnsafeBytes { rawSrc in
            out.withUnsafeMutableBytes { rawDst in
                let src = rawSrc.bindMemory(to: Int16.self)
                let dst = rawDst.bindMemory(to: Int16.self)
                for i in 0..<dstCount {
                    let pos = Double(i) * ratio
                    let idx = min(srcCount - 1, max(0, Int(pos)))
                    let next = min(srcCount - 1, idx + 1)
                    let frac = pos - Double(idx)
                    let s0 = Double(src[idx])
                    let s1 = Double(src[next])
                    let interp = Int(s0 + (s1 - s0) * frac)
                    dst[i] = Int16(clamping: interp)
                }
            }
        }
        return out
    }
}

/// Offline iOS AVSpeechSynthesizer -> 16 kHz mono Int16 PCM fallback (zero cloud API required)
final class SystemTtsSynthesizer {
    private let synthesizer = AVSpeechSynthesizer()

    func synthesizePcm16k(text: String, speechSpeed: Double) async -> PcmAudio? {
        await withCheckedContinuation { continuation in
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            let mapped = Float(0.5 * speechSpeed)
            utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, mapped))

            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: 16000,
                channels: 1,
                interleaved: true
            ) else {
                continuation.resume(returning: nil)
                return
            }

            var accumulated = Data()
            var finished = false
            var converter: AVAudioConverter?

            synthesizer.write(utterance) { buffer in
                guard !finished else { return }
                guard let pcmBuf = buffer as? AVAudioPCMBuffer else { return }
                if pcmBuf.frameLength == 0 {
                    finished = true
                    if accumulated.isEmpty {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(returning: PcmAudio(pcm16Mono: accumulated, sampleRate: 16000))
                    }
                    return
                }

                if converter == nil || converter?.inputFormat != pcmBuf.format {
                    converter = AVAudioConverter(from: pcmBuf.format, to: targetFormat)
                }
                guard let conv = converter else { return }

                let ratio = targetFormat.sampleRate / pcmBuf.format.sampleRate
                let outCap = AVAudioFrameCount(Double(pcmBuf.frameLength) * ratio + 64)
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { return }

                var provided = false
                var err: NSError?
                conv.convert(to: outBuf, error: &err) { _, outStatus in
                    if provided {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    provided = true
                    outStatus.pointee = .haveData
                    return pcmBuf
                }

                if err == nil, outBuf.frameLength > 0, let ptr = outBuf.int16ChannelData?[0] {
                    accumulated.append(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
                }
            }
        }
    }
}
