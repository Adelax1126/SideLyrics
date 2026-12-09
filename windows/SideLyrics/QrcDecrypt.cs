// QQ Music's QRC lyric cipher: a non-standard triple DES followed by zlib.
//
// This file is a C# port of DESHelper.cs and Decrypter.cs from WXRIW/QQMusicDecoder
// (https://github.com/WXRIW/QQMusicDecoder, commit 0837a3a), which is MIT licensed,
// Copyright (c) 2023 WXRIW, by way of the Swift port in Sources/SideLyrics/QRCDecrypt.swift.
// The full notice is in THIRD_PARTY_NOTICES.md.

using System.IO.Compression;

namespace SideLyrics;

/// Port of DESHelper.cs. The cipher deviates from textbook DES (S-box entries, the key
/// compression offset, byte order inside each block), so System.Security.Cryptography cannot
/// stand in for it.
static class QQMusicDes
{
    public enum Mode { Encrypt, Decrypt }

    static uint Bitnum(byte[] a, int offset, int b, int c) =>
        (uint)((a[offset + b / 32 * 4 + 3 - b % 32 / 8] >> (7 - b % 8)) & 0x01) << c;

    static byte BitnumIntR(uint a, int b, int c) => (byte)(((a >> (31 - b)) & 0x0000_0001) << c);

    static uint BitnumIntL(uint a, int b, int c) => ((a << b) & 0x8000_0000) >> c;

    static int SboxBit(byte a) => (a & 0x20) | ((a & 0x1f) >> 1) | ((a & 0x01) << 4);

    static readonly byte[] Sbox1 =
    {
        14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
        0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
        4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
        15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
    };

    static readonly byte[] Sbox2 =
    {
        15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
        3, 13, 4, 7, 15, 2, 8, 15, 12, 0, 1, 10, 6, 9, 11, 5,
        0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
        13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
    };

    static readonly byte[] Sbox3 =
    {
        10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
        13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
        13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
        1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
    };

    static readonly byte[] Sbox4 =
    {
        7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
        13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
        10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
        3, 15, 0, 6, 10, 10, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
    };

    static readonly byte[] Sbox5 =
    {
        2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
        14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
        4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
        11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
    };

    static readonly byte[] Sbox6 =
    {
        12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
        10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
        9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
        4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
    };

    static readonly byte[] Sbox7 =
    {
        4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
        13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
        1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
        6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
    };

    static readonly byte[] Sbox8 =
    {
        13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
        1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
        7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
        2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
    };

    /// KeySchedule: sixteen 6-byte round keys from the 8-byte key at `offset`.
    public static byte[][] KeySchedule(byte[] key, int offset, Mode mode)
    {
        int[] keyRndShift = { 1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1 };
        int[] keyPermC = { 56, 48, 40, 32, 24, 16, 8, 0, 57, 49, 41, 33, 25, 17,
                           9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35 };
        int[] keyPermD = { 62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21,
                           13, 5, 60, 52, 44, 36, 28, 20, 12, 4, 27, 19, 11, 3 };
        int[] keyCompression = { 13, 16, 10, 23, 0, 4, 2, 27, 14, 5, 20, 9,
                                 22, 18, 11, 3, 25, 7, 15, 6, 26, 19, 12, 1,
                                 40, 51, 30, 36, 46, 54, 29, 39, 50, 44, 32, 47,
                                 43, 48, 38, 55, 33, 52, 45, 41, 49, 35, 28, 31 };
        var schedule = new byte[16][];
        for (int i = 0; i < 16; i++) schedule[i] = new byte[6];

        uint c = 0, d = 0;
        for (int i = 0; i < 28; i++)
        {
            c |= Bitnum(key, offset, keyPermC[i], 31 - i);
            d |= Bitnum(key, offset, keyPermD[i], 31 - i);
        }

        for (int i = 0; i < 16; i++)
        {
            c = ((c << keyRndShift[i]) | (c >> (28 - keyRndShift[i]))) & 0xffff_fff0;
            d = ((d << keyRndShift[i]) | (d >> (28 - keyRndShift[i]))) & 0xffff_fff0;

            int toGen = mode == Mode.Decrypt ? 15 - i : i;
            for (int j = 0; j < 24; j++)
                schedule[toGen][j / 8] |= BitnumIntR(c, keyCompression[j], 7 - (j % 8));
            for (int j = 24; j < 48; j++)
                schedule[toGen][j / 8] |= BitnumIntR(d, keyCompression[j] - 27, 7 - (j % 8));
        }
        return schedule;
    }

    /// IP: the initial permutation, into two 32-bit halves.
    static uint[] Ip(byte[] input, int offset)
    {
        // state[0] takes bits 57, 49, ... 7; state[1] takes the bit before each of those.
        int[] order = { 57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
                        61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7 };
        var state = new uint[2];
        for (int i = 0; i < order.Length; i++)
        {
            state[0] |= Bitnum(input, offset, order[i], 31 - i);
            state[1] |= Bitnum(input, offset, order[i] - 1, 31 - i);
        }
        return state;
    }

    /// InvIP: the final permutation, back into 8 bytes.
    static byte[] InvIp(uint[] state)
    {
        var output = new byte[8];
        // Bytes come out in the order 3, 2, 1, 0, 7, 6, 5, 4; byte n of that list interleaves
        // bits 7 - n, 15 - n, 23 - n and 31 - n of state[1] and state[0].
        int[] indices = { 3, 2, 1, 0, 7, 6, 5, 4 };
        for (int n = 0; n < 8; n++)
        {
            int index = indices[n];
            for (int k = 0; k < 4; k++)
            {
                output[index] |= BitnumIntR(state[1], 7 - n + 8 * k, 7 - 2 * k);
                output[index] |= BitnumIntR(state[0], 7 - n + 8 * k, 6 - 2 * k);
            }
        }
        return output;
    }

    /// F: the round function.
    static uint F(uint state, byte[] key)
    {
        uint t1 = BitnumIntL(state, 31, 0) | ((state & 0xf000_0000) >> 1) | BitnumIntL(state, 4, 5) |
                  BitnumIntL(state, 3, 6) | ((state & 0x0f00_0000) >> 3) | BitnumIntL(state, 8, 11) |
                  BitnumIntL(state, 7, 12) | ((state & 0x00f0_0000) >> 5) | BitnumIntL(state, 12, 17) |
                  BitnumIntL(state, 11, 18) | ((state & 0x000f_0000) >> 7) | BitnumIntL(state, 16, 23);

        uint t2 = BitnumIntL(state, 15, 0) | ((state & 0x0000_f000) << 15) | BitnumIntL(state, 20, 5) |
                  BitnumIntL(state, 19, 6) | ((state & 0x0000_0f00) << 13) | BitnumIntL(state, 24, 11) |
                  BitnumIntL(state, 23, 12) | ((state & 0x0000_00f0) << 11) | BitnumIntL(state, 28, 17) |
                  BitnumIntL(state, 27, 18) | ((state & 0x0000_000f) << 9) | BitnumIntL(state, 0, 23);

        byte[] lrgstate =
        {
            (byte)((t1 >> 24) & 0xff), (byte)((t1 >> 16) & 0xff), (byte)((t1 >> 8) & 0xff),
            (byte)((t2 >> 24) & 0xff), (byte)((t2 >> 16) & 0xff), (byte)((t2 >> 8) & 0xff),
        };
        for (int i = 0; i < 6; i++) lrgstate[i] ^= key[i];

        static uint S(byte[] box, int index, int shift) => (uint)box[SboxBit((byte)index)] << shift;
        uint substituted = S(Sbox1, lrgstate[0] >> 2, 28) |
                           S(Sbox2, ((lrgstate[0] & 0x03) << 4) | (lrgstate[1] >> 4), 24) |
                           S(Sbox3, ((lrgstate[1] & 0x0f) << 2) | (lrgstate[2] >> 6), 20) |
                           S(Sbox4, lrgstate[2] & 0x3f, 16) |
                           S(Sbox5, lrgstate[3] >> 2, 12) |
                           S(Sbox6, ((lrgstate[3] & 0x03) << 4) | (lrgstate[4] >> 4), 8) |
                           S(Sbox7, ((lrgstate[4] & 0x0f) << 2) | (lrgstate[5] >> 6), 4) |
                           S(Sbox8, lrgstate[5] & 0x3f, 0);

        // Output bit i comes from bit `permutation[i]` of the substituted word.
        int[] permutation = { 15, 6, 19, 20, 28, 11, 27, 16, 0, 14, 22, 25, 4, 17, 30, 9,
                              1, 7, 23, 13, 31, 26, 2, 8, 18, 12, 29, 5, 21, 10, 3, 24 };
        uint result = 0;
        for (int i = 0; i < permutation.Length; i++) result |= BitnumIntL(substituted, permutation[i], i);
        return result;
    }

    /// Crypt: one DES pass over the 8-byte block at `offset`.
    public static byte[] Crypt(byte[] input, int offset, byte[][] key)
    {
        var state = Ip(input, offset);
        for (int idx = 0; idx < 15; idx++)
        {
            uint t = state[1];
            state[1] = F(state[1], key[idx]) ^ state[0];
            state[0] = t;
        }
        state[0] = F(state[1], key[15]) ^ state[0];
        return InvIp(state);
    }

    /// TripleDESKeySetup: three schedules from a 24-byte key.
    public static byte[][][] TripleDesKeySetup(byte[] key, Mode mode) => mode == Mode.Encrypt
        ? new[] { KeySchedule(key, 0, Mode.Encrypt), KeySchedule(key, 8, Mode.Decrypt), KeySchedule(key, 16, Mode.Encrypt) }
        : new[] { KeySchedule(key, 16, Mode.Decrypt), KeySchedule(key, 8, Mode.Encrypt), KeySchedule(key, 0, Mode.Decrypt) };

    /// TripleDESCrypt: the three passes over one block.
    public static byte[] TripleDesCrypt(byte[] input, int offset, byte[][][] key)
    {
        var output = Crypt(input, offset, key[0]);
        output = Crypt(output, 0, key[1]);
        return Crypt(output, 0, key[2]);
    }
}

/// Port of Decrypter.cs.
static class QrcDecrypt
{
    static readonly byte[][][] Schedule =
        QQMusicDes.TripleDesKeySetup(Encoding.ASCII.GetBytes("!@#)(*$%123ZXC!@!@#)(NHL"), QQMusicDes.Mode.Decrypt);

    /// DecryptLyrics: the hex payload of GetPlayLyricInfo to the QRC XML text.
    public static string? Decrypt(string hex)
    {
        byte[] encrypted;
        try { encrypted = Convert.FromHexString(hex); }
        catch (FormatException) { return null; }
        if (encrypted.Length == 0 || encrypted.Length % 8 != 0) return null;
        var data = new byte[encrypted.Length];
        for (int i = 0; i < encrypted.Length; i += 8)
            QQMusicDes.TripleDesCrypt(encrypted, i, Schedule).CopyTo(data, i);
        try
        {
            using var zlib = new ZLibStream(new MemoryStream(data), CompressionMode.Decompress);
            using var output = new MemoryStream();
            zlib.CopyTo(output);
            return Encoding.UTF8.GetString(output.ToArray());
        }
        catch (InvalidDataException) { return null; }
    }
}
