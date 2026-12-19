import EQDSP
import Foundation
import XCTest

final class EQDSPTests: XCTestCase {
    private let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    /// Plays a stereo sine through the engine and returns the measured gain in dB.
    private func measureGain(gains: [Float], preampDb: Float = 0, sampleRate: Double = 48_000, frequency: Double) -> Double {
        guard let engine = eq_engine_create() else { XCTFail("alloc"); return .nan }
        defer { eq_engine_destroy(engine) }

        frequencies.withUnsafeBufferPointer { f in
            gains.withUnsafeBufferPointer { g in
                eq_engine_set_params(engine, f.baseAddress, g.baseAddress, Int32(gains.count), 1.41, preampDb, 1.0, sampleRate)
            }
        }

        let frames = Int(sampleRate) // 1 second, interleaved stereo
        var input = [Float](repeating: 0, count: frames * 2)
        var output = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let s = Float(0.25 * sin(2 * .pi * frequency * Double(i) / sampleRate))
            input[2 * i] = s
            input[2 * i + 1] = s
        }

        input.withUnsafeBufferPointer { inBuf in
            output.withUnsafeMutableBufferPointer { outBuf in
                let inPtrs: [UnsafePointer<Float>?] = [inBuf.baseAddress!, inBuf.baseAddress! + 1]
                let outPtrs: [UnsafeMutablePointer<Float>?] = [outBuf.baseAddress!, outBuf.baseAddress! + 1]
                let strides: [UInt32] = [2, 2]
                eq_engine_process(engine, inPtrs, strides, 2, outPtrs, strides, 2, UInt32(frames))
            }
        }

        // Skip the first half to ignore the filter's settling time.
        var pIn = 0.0, pOut = 0.0
        for i in (frames / 2)..<frames {
            pIn += Double(input[2 * i] * input[2 * i])
            pOut += Double(output[2 * i] * output[2 * i])
        }
        return 10 * log10(pOut / pIn)
    }

    func testFlatIsTransparent() {
        let flat = [Float](repeating: 0, count: 10)
        XCTAssertEqual(measureGain(gains: flat, frequency: 1000), 0, accuracy: 0.01)
        XCTAssertEqual(measureGain(gains: flat, frequency: 60), 0, accuracy: 0.01)
    }

    func testBandCenterGain() {
        var gains = [Float](repeating: 0, count: 10)
        gains[5] = 6 // 1 kHz
        XCTAssertEqual(measureGain(gains: gains, frequency: 1000), 6, accuracy: 0.05)
        XCTAssertLessThan(measureGain(gains: gains, frequency: 4000), 0.5)
    }

    func testPreampHeadroom() {
        let flat = [Float](repeating: 0, count: 10)
        XCTAssertEqual(measureGain(gains: flat, preampDb: -6, frequency: 1000), -6, accuracy: 0.05)
    }

    func testHighBandAt44kHzIsStable() {
        let treble: [Float] = [0, 0, 0, 0, 0, 0.5, 2, 4, 5, 6]
        let gain = measureGain(gains: treble, sampleRate: 44_100, frequency: 16_000)
        XCTAssertTrue(gain.isFinite)
        XCTAssertEqual(gain, 6, accuracy: 1)
    }

    func testSpatialKeepsCentreAndWidensSides() {
        guard let engine = eq_engine_create() else { return XCTFail("alloc") }
        defer { eq_engine_destroy(engine) }
        let gains = [Float](repeating: 0, count: 10)
        frequencies.withUnsafeBufferPointer { f in
            gains.withUnsafeBufferPointer { g in
                eq_engine_set_params(engine, f.baseAddress, g.baseAddress, 10, 1.41, 0, 1.5, 48_000)
            }
        }
        func run(_ l: Float, _ r: Float) -> (Float, Float) {
            let input: [Float] = [l, r]
            var output: [Float] = [0, 0]
            input.withUnsafeBufferPointer { i in
                output.withUnsafeMutableBufferPointer { o in
                    let ins: [UnsafePointer<Float>?] = [i.baseAddress!, i.baseAddress! + 1]
                    let outs: [UnsafeMutablePointer<Float>?] = [o.baseAddress!, o.baseAddress! + 1]
                    let strides: [UInt32] = [2, 2]
                    eq_engine_process(engine, ins, strides, 2, outs, strides, 2, 1)
                }
            }
            return (output[0], output[1])
        }
        let centre = run(0.3, 0.3)
        XCTAssertEqual(centre.0, 0.3, accuracy: 1e-5)
        XCTAssertEqual(centre.1, 0.3, accuracy: 1e-5)
        let side = run(0.4, 0)
        XCTAssertEqual(side.0, 0.5, accuracy: 1e-5)
        XCTAssertEqual(side.1, -0.1, accuracy: 1e-5)
    }
}
