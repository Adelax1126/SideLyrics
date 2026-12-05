// QQ Music's QRC lyric cipher: a non-standard triple DES followed by zlib.
//
// This file is a Swift port of DESHelper.cs and Decrypter.cs from WXRIW/QQMusicDecoder
// (https://github.com/WXRIW/QQMusicDecoder, commit 0837a3a), which is MIT licensed,
// Copyright (c) 2023 WXRIW. The full notice is in THIRD_PARTY_NOTICES.md.

import Foundation

/// Port of DESHelper.cs. The cipher deviates from textbook DES (S-box entries, the key
/// compression offset, byte order inside each block), so CommonCrypto cannot stand in for it.
enum QQMusicDES {
    enum Mode { case encrypt, decrypt }

    private static func bitnum(_ a: ArraySlice<UInt8>, _ b: Int, _ c: Int) -> UInt32 {
        UInt32((a[a.startIndex + b / 32 * 4 + 3 - b % 32 / 8] >> (7 - b % 8)) & 0x01) << c
    }

    private static func bitnumIntR(_ a: UInt32, _ b: Int, _ c: Int) -> UInt8 {
        UInt8(((a >> (31 - b)) & 0x0000_0001) << c)
    }

    private static func bitnumIntL(_ a: UInt32, _ b: Int, _ c: Int) -> UInt32 {
        ((a << b) & 0x8000_0000) >> c
    }

    private static func sboxBit(_ a: UInt8) -> Int {
        Int((a & 0x20) | ((a & 0x1f) >> 1) | ((a & 0x01) << 4))
    }

    private static let sbox1: [UInt8] = [
        14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
        0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
        4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
        15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
    ]

    private static let sbox2: [UInt8] = [
        15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
        3, 13, 4, 7, 15, 2, 8, 15, 12, 0, 1, 10, 6, 9, 11, 5,
        0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
        13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
    ]

    private static let sbox3: [UInt8] = [
        10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
        13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
        13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
        1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
    ]

    private static let sbox4: [UInt8] = [
        7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
        13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
        10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
        3, 15, 0, 6, 10, 10, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
    ]

    private static let sbox5: [UInt8] = [
        2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
        14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
        4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
        11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
    ]

    private static let sbox6: [UInt8] = [
        12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
        10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
        9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
        4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
    ]

    private static let sbox7: [UInt8] = [
        4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
        13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
        1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
        6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
    ]

    private static let sbox8: [UInt8] = [
        13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
        1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
        7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
        2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
    ]

    /// KeySchedule: sixteen 6-byte round keys from an 8-byte key.
    static func keySchedule(_ key: ArraySlice<UInt8>, mode: Mode) -> [[UInt8]] {
        let keyRndShift = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1]
        let keyPermC = [56, 48, 40, 32, 24, 16, 8, 0, 57, 49, 41, 33, 25, 17,
                        9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35]
        let keyPermD = [62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21,
                        13, 5, 60, 52, 44, 36, 28, 20, 12, 4, 27, 19, 11, 3]
        let keyCompression = [13, 16, 10, 23, 0, 4, 2, 27, 14, 5, 20, 9,
                              22, 18, 11, 3, 25, 7, 15, 6, 26, 19, 12, 1,
                              40, 51, 30, 36, 46, 54, 29, 39, 50, 44, 32, 47,
                              43, 48, 38, 55, 33, 52, 45, 41, 49, 35, 28, 31]
        var schedule = [[UInt8]](repeating: [UInt8](repeating: 0, count: 6), count: 16)

        var c: UInt32 = 0, d: UInt32 = 0
        for i in 0..<28 {
            c |= bitnum(key, keyPermC[i], 31 - i)
            d |= bitnum(key, keyPermD[i], 31 - i)
        }

        for i in 0..<16 {
            c = ((c << keyRndShift[i]) | (c >> (28 - keyRndShift[i]))) & 0xffff_fff0
            d = ((d << keyRndShift[i]) | (d >> (28 - keyRndShift[i]))) & 0xffff_fff0

            let toGen = mode == .decrypt ? 15 - i : i
            for j in 0..<24 {
                schedule[toGen][j / 8] |= bitnumIntR(c, keyCompression[j], 7 - (j % 8))
            }
            for j in 24..<48 {
                schedule[toGen][j / 8] |= bitnumIntR(d, keyCompression[j] - 27, 7 - (j % 8))
            }
        }
        return schedule
    }

    /// IP: the initial permutation, into two 32-bit halves.
    private static func ip(_ input: ArraySlice<UInt8>) -> [UInt32] {
        // state[0] takes bits 57, 49, ... 7; state[1] takes the bit before each of those.
        let order = [57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
                     61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7]
        var state: [UInt32] = [0, 0]
        for (i, bit) in order.enumerated() {
            state[0] |= bitnum(input, bit, 31 - i)
            state[1] |= bitnum(input, bit - 1, 31 - i)
        }
        return state
    }

    /// InvIP: the final permutation, back into 8 bytes.
    private static func invIP(_ state: [UInt32]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 8)
        // Bytes come out in the order 3, 2, 1, 0, 7, 6, 5, 4; byte n of that list interleaves
        // bits 7 - n, 15 - n, 23 - n and 31 - n of state[1] and state[0].
        for (n, index) in [3, 2, 1, 0, 7, 6, 5, 4].enumerated() {
            for k in 0..<4 {
                output[index] |= bitnumIntR(state[1], 7 - n + 8 * k, 7 - 2 * k)
                output[index] |= bitnumIntR(state[0], 7 - n + 8 * k, 6 - 2 * k)
            }
        }
        return output
    }

    /// F: the round function.
    private static func f(_ state: UInt32, _ key: [UInt8]) -> UInt32 {
        let t1 = bitnumIntL(state, 31, 0) | ((state & 0xf000_0000) >> 1) | bitnumIntL(state, 4, 5) |
            bitnumIntL(state, 3, 6) | ((state & 0x0f00_0000) >> 3) | bitnumIntL(state, 8, 11) |
            bitnumIntL(state, 7, 12) | ((state & 0x00f0_0000) >> 5) | bitnumIntL(state, 12, 17) |
            bitnumIntL(state, 11, 18) | ((state & 0x000f_0000) >> 7) | bitnumIntL(state, 16, 23)

        let t2 = bitnumIntL(state, 15, 0) | ((state & 0x0000_f000) << 15) | bitnumIntL(state, 20, 5) |
            bitnumIntL(state, 19, 6) | ((state & 0x0000_0f00) << 13) | bitnumIntL(state, 24, 11) |
            bitnumIntL(state, 23, 12) | ((state & 0x0000_00f0) << 11) | bitnumIntL(state, 28, 17) |
            bitnumIntL(state, 27, 18) | ((state & 0x0000_000f) << 9) | bitnumIntL(state, 0, 23)

        var lrgstate: [UInt8] = [
            UInt8((t1 >> 24) & 0xff), UInt8((t1 >> 16) & 0xff), UInt8((t1 >> 8) & 0xff),
            UInt8((t2 >> 24) & 0xff), UInt8((t2 >> 16) & 0xff), UInt8((t2 >> 8) & 0xff),
        ]
        for i in 0..<6 { lrgstate[i] ^= key[i] }

        func s(_ box: [UInt8], _ index: UInt8, _ shift: UInt32) -> UInt32 { UInt32(box[sboxBit(index)]) << shift }
        let substituted = s(sbox1, lrgstate[0] >> 2, 28) |
            s(sbox2, ((lrgstate[0] & 0x03) << 4) | (lrgstate[1] >> 4), 24) |
            s(sbox3, ((lrgstate[1] & 0x0f) << 2) | (lrgstate[2] >> 6), 20) |
            s(sbox4, lrgstate[2] & 0x3f, 16) |
            s(sbox5, lrgstate[3] >> 2, 12) |
            s(sbox6, ((lrgstate[3] & 0x03) << 4) | (lrgstate[4] >> 4), 8) |
            s(sbox7, ((lrgstate[4] & 0x0f) << 2) | (lrgstate[5] >> 6), 4) |
            s(sbox8, lrgstate[5] & 0x3f, 0)

        // Output bit i comes from bit `permutation[i]` of the substituted word.
        let permutation = [15, 6, 19, 20, 28, 11, 27, 16, 0, 14, 22, 25, 4, 17, 30, 9,
                           1, 7, 23, 13, 31, 26, 2, 8, 18, 12, 29, 5, 21, 10, 3, 24]
        var result: UInt32 = 0
        for (i, bit) in permutation.enumerated() { result |= bitnumIntL(substituted, bit, i) }
        return result
    }

    /// Crypt: one DES pass over an 8-byte block.
    static func crypt(_ input: ArraySlice<UInt8>, _ key: [[UInt8]]) -> [UInt8] {
        var state = ip(input)
        for idx in 0..<15 {
            let t = state[1]
            state[1] = f(state[1], key[idx]) ^ state[0]
            state[0] = t
        }
        state[0] = f(state[1], key[15]) ^ state[0]
        return invIP(state)
    }

    /// TripleDESKeySetup: three schedules from a 24-byte key.
    static func tripleDESKeySetup(_ key: [UInt8], mode: Mode) -> [[[UInt8]]] {
        switch mode {
        case .encrypt:
            return [keySchedule(key[0...], mode: .encrypt), keySchedule(key[8...], mode: .decrypt), keySchedule(key[16...], mode: .encrypt)]
        case .decrypt:
            return [keySchedule(key[16...], mode: .decrypt), keySchedule(key[8...], mode: .encrypt), keySchedule(key[0...], mode: .decrypt)]
        }
    }

    /// TripleDESCrypt: the three passes over one block.
    static func tripleDESCrypt(_ input: ArraySlice<UInt8>, _ key: [[[UInt8]]]) -> [UInt8] {
        var output = crypt(input, key[0])
        output = crypt(output[...], key[1])
        return crypt(output[...], key[2])
    }
}

/// Port of Decrypter.cs.
enum QRCDecrypt {
    private static let qqKey = Array("!@#)(*$%123ZXC!@!@#)(NHL".utf8)
    private static let schedule = QQMusicDES.tripleDESKeySetup(qqKey, mode: .decrypt)

    /// DecryptLyrics: the hex payload of GetPlayLyricInfo to the QRC XML text.
    static func decrypt(hex: String) -> String? {
        guard let encrypted = bytes(fromHex: hex), !encrypted.isEmpty, encrypted.count % 8 == 0 else { return nil }
        var data = [UInt8]()
        data.reserveCapacity(encrypted.count)
        for i in stride(from: 0, to: encrypted.count, by: 8) {
            data += QQMusicDES.tripleDESCrypt(encrypted[i..<i + 8], schedule)
        }
        // The plaintext is a zlib stream; NSData's .zlib wants raw DEFLATE, hence no 2-byte header.
        guard data.count > 2, let inflated = try? (Data(data.dropFirst(2)) as NSData).decompressed(using: .zlib) else { return nil }
        return String(data: inflated as Data, encoding: .utf8)
    }

    private static func bytes(fromHex hex: String) -> [UInt8]? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(digits.count / 2)
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        return bytes
    }
}
