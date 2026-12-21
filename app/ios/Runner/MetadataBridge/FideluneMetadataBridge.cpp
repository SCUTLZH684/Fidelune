#include "FideluneMetadataBridge.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <string>
#include <vector>

#if defined(__APPLE__)
#include <CommonCrypto/CommonDigest.h>
#endif

#include <taglib/aifffile.h>
#include <taglib/apefile.h>
#include <taglib/apeitem.h>
#include <taglib/apetag.h>
#include <taglib/attachedpictureframe.h>
#include <taglib/audioproperties.h>
#include <taglib/dsffile.h>
#include <taglib/fileref.h>
#include <taglib/flacfile.h>
#include <taglib/flacpicture.h>
#include <taglib/id3v2tag.h>
#include <taglib/mp4coverart.h>
#include <taglib/mp4file.h>
#include <taglib/mp4tag.h>
#include <taglib/mpegfile.h>
#include <taglib/oggflacfile.h>
#include <taglib/opusfile.h>
#include <taglib/tag.h>
#include <taglib/tbytevector.h>
#include <taglib/tfile.h>
#include <taglib/tpropertymap.h>
#include <taglib/tvariant.h>
#include <taglib/unsynchronizedlyricsframe.h>
#include <taglib/vorbisfile.h>
#include <taglib/wavfile.h>
#include <taglib/wavpackfile.h>
#include <taglib/xiphcomment.h>

#if __has_include(<uchardet/uchardet.h>)
#include <uchardet/uchardet.h>
#else
#include <uchardet.h>
#endif

namespace {

constexpr size_t kMaxArtworkBytes = 64u * 1024u * 1024u; /* 64 MiB safety cap */

char *dup_cstr(const std::string &s) {
    if (s.empty()) {
        return nullptr;
    }
    char *buf = static_cast<char *>(std::malloc(s.size() + 1));
    if (!buf) {
        return nullptr;
    }
    std::memcpy(buf, s.data(), s.size());
    buf[s.size()] = '\0';
    return buf;
}

std::string trim_copy(const std::string &s) {
    size_t start = 0;
    while (start < s.size() && std::isspace(static_cast<unsigned char>(s[start]))) {
        ++start;
    }
    size_t end = s.size();
    while (end > start && std::isspace(static_cast<unsigned char>(s[end - 1]))) {
        --end;
    }
    return s.substr(start, end - start);
}

std::string to_lower_ascii(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
    });
    return s;
}

#if !defined(__APPLE__)
/* Minimal portable SHA-256 fallback for non-Apple test builds. */
struct FallbackSha256 {
    uint32_t state[8];
    uint64_t bitlen;
    uint8_t data[64];
    size_t datalen;

    static constexpr uint32_t kK[64] = {
        0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
        0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
        0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
        0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
        0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
        0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
        0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
        0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
    };

    static inline uint32_t rotr(uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); }

    void init() {
        datalen = 0;
        bitlen = 0;
        state[0] = 0x6a09e667u;
        state[1] = 0xbb67ae85u;
        state[2] = 0x3c6ef372u;
        state[3] = 0xa54ff53au;
        state[4] = 0x510e527fu;
        state[5] = 0x9b05688cu;
        state[6] = 0x1f83d9abu;
        state[7] = 0x5be0cd19u;
    }

    void transform() {
        uint32_t m[64];
        for (int i = 0; i < 16; ++i) {
            m[i] = (static_cast<uint32_t>(data[i * 4]) << 24) |
                   (static_cast<uint32_t>(data[i * 4 + 1]) << 16) |
                   (static_cast<uint32_t>(data[i * 4 + 2]) << 8) |
                   static_cast<uint32_t>(data[i * 4 + 3]);
        }
        for (int i = 16; i < 64; ++i) {
            uint32_t s0 = rotr(m[i - 15], 7) ^ rotr(m[i - 15], 18) ^ (m[i - 15] >> 3);
            uint32_t s1 = rotr(m[i - 2], 17) ^ rotr(m[i - 2], 19) ^ (m[i - 2] >> 10);
            m[i] = m[i - 16] + s0 + m[i - 7] + s1;
        }
        uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
        uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
        for (int i = 0; i < 64; ++i) {
            uint32_t s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t t1 = h + s1 + ch + kK[i] + m[i];
            uint32_t s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = s0 + maj;
            h = g; g = f; f = e; e = d + t1;
            d = c; c = b; b = a; a = t1 + t2;
        }
        state[0] += a; state[1] += b; state[2] += c; state[3] += d;
        state[4] += e; state[5] += f; state[6] += g; state[7] += h;
    }

    void update(const uint8_t *in, size_t len) {
        for (size_t i = 0; i < len; ++i) {
            data[datalen++] = in[i];
            if (datalen == 64) {
                transform();
                bitlen += 512;
                datalen = 0;
            }
        }
    }

    void final(uint8_t hash[32]) {
        size_t i = datalen;
        if (datalen < 56) {
            data[i++] = 0x80;
            while (i < 56) data[i++] = 0x00;
        } else {
            data[i++] = 0x80;
            while (i < 64) data[i++] = 0x00;
            transform();
            std::memset(data, 0, 56);
        }
        bitlen += static_cast<uint64_t>(datalen) * 8u;
        for (int j = 0; j < 8; ++j) {
            data[63 - j] = static_cast<uint8_t>((bitlen >> (j * 8)) & 0xFFu);
        }
        transform();
        for (int j = 0; j < 8; ++j) {
            hash[j * 4 + 0] = static_cast<uint8_t>((state[j] >> 24) & 0xFFu);
            hash[j * 4 + 1] = static_cast<uint8_t>((state[j] >> 16) & 0xFFu);
            hash[j * 4 + 2] = static_cast<uint8_t>((state[j] >> 8) & 0xFFu);
            hash[j * 4 + 3] = static_cast<uint8_t>(state[j] & 0xFFu);
        }
    }
};
#endif

void compute_sha256_hex(const uint8_t *data, size_t len, char out_hex[65]) {
    uint8_t digest[32] = {0};
#if defined(__APPLE__)
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    size_t offset = 0;
    while (offset < len) {
        size_t chunk = std::min(len - offset, static_cast<size_t>(1u << 24));
        CC_SHA256_Update(&ctx, data + offset, static_cast<CC_LONG>(chunk));
        offset += chunk;
    }
    CC_SHA256_Final(digest, &ctx);
#else
    FallbackSha256 ctx;
    ctx.init();
    if (len > 0) {
        ctx.update(data, len);
    }
    ctx.final(digest);
#endif
    static const char kHex[] = "0123456789abcdef";
    for (int i = 0; i < 32; ++i) {
        out_hex[i * 2] = kHex[(digest[i] >> 4) & 0x0F];
        out_hex[i * 2 + 1] = kHex[digest[i] & 0x0F];
    }
    out_hex[64] = '\0';
}

std::string infer_mime_from_bytes(const TagLib::ByteVector &bytes, const std::string &hint) {
    if (!hint.empty()) {
        return hint;
    }
    if (bytes.size() >= 3 &&
        static_cast<uint8_t>(bytes[0]) == 0xFF &&
        static_cast<uint8_t>(bytes[1]) == 0xD8 &&
        static_cast<uint8_t>(bytes[2]) == 0xFF) {
        return "image/jpeg";
    }
    if (bytes.size() >= 8 &&
        static_cast<uint8_t>(bytes[0]) == 0x89 &&
        bytes[1] == 'P' && bytes[2] == 'N' && bytes[3] == 'G') {
        return "image/png";
    }
    if (bytes.size() >= 12 &&
        bytes[0] == 'R' && bytes[1] == 'I' && bytes[2] == 'F' && bytes[3] == 'F' &&
        bytes[8] == 'W' && bytes[9] == 'E' && bytes[10] == 'B' && bytes[11] == 'P') {
        return "image/webp";
    }
    if (bytes.size() >= 4 &&
        bytes[0] == 'G' && bytes[1] == 'I' && bytes[2] == 'F' && bytes[3] == '8') {
        return "image/gif";
    }
    if (bytes.size() >= 2 && bytes[0] == 'B' && bytes[1] == 'M') {
        return "image/bmp";
    }
    return "application/octet-stream";
}

struct ExtractedArtwork {
    TagLib::ByteVector data;
    std::string mime;
    bool found = false;
};

bool pick_from_flac_pictures(const TagLib::List<TagLib::FLAC::Picture *> &pics, ExtractedArtwork &out) {
    const TagLib::FLAC::Picture *best = nullptr;
    for (const auto *pic : pics) {
        if (!pic || pic->data().isEmpty() || pic->data().size() > kMaxArtworkBytes) {
            continue;
        }
        if (!best) {
            best = pic;
        }
        if (pic->type() == TagLib::FLAC::Picture::FrontCover) {
            best = pic;
            break;
        }
    }
    if (!best) {
        return false;
    }
    out.data = best->data();
    out.mime = infer_mime_from_bytes(out.data, best->mimeType().to8Bit(true));
    out.found = true;
    return true;
}

bool pick_from_id3v2(const TagLib::ID3v2::Tag *tag, ExtractedArtwork &out) {
    if (!tag) {
        return false;
    }
    const auto &map = tag->frameListMap();
    auto it = map.find("APIC");
    if (it == map.end()) {
        return false;
    }
    const TagLib::ID3v2::AttachedPictureFrame *best = nullptr;
    for (const auto *frame : it->second) {
        const auto *apic = dynamic_cast<const TagLib::ID3v2::AttachedPictureFrame *>(frame);
        if (!apic || apic->picture().isEmpty() || apic->picture().size() > kMaxArtworkBytes) {
            continue;
        }
        if (!best) {
            best = apic;
        }
        if (apic->type() == TagLib::ID3v2::AttachedPictureFrame::FrontCover) {
            best = apic;
            break;
        }
    }
    if (!best) {
        return false;
    }
    out.data = best->picture();
    out.mime = infer_mime_from_bytes(out.data, best->mimeType().to8Bit(true));
    out.found = true;
    return true;
}

bool pick_from_ape(const TagLib::APE::Tag *tag, ExtractedArtwork &out) {
    if (!tag) {
        return false;
    }
    const auto &items = tag->itemListMap();
    const char *keys[] = {"COVER ART (FRONT)", "Cover Art (Front)", "COVER ART (OTHER)", "Cover Art (Other)"};
    for (const char *key : keys) {
        for (const auto &kv : items) {
            if (to_lower_ascii(kv.first.to8Bit(true)) != to_lower_ascii(key)) {
                continue;
            }
            if (kv.second.type() != TagLib::APE::Item::Binary) {
                continue;
            }
            TagLib::ByteVector raw = kv.second.binaryData();
            int nul = raw.find('\0');
            if (nul >= 0 && static_cast<size_t>(nul + 1) < raw.size()) {
                TagLib::ByteVector img = raw.mid(static_cast<unsigned int>(nul + 1));
                if (!img.isEmpty() && img.size() <= kMaxArtworkBytes) {
                    out.data = img;
                    out.mime = infer_mime_from_bytes(out.data, "");
                    out.found = true;
                    return true;
                }
            }
        }
    }
    return false;
}

bool extract_primary_artwork(TagLib::File *file, ExtractedArtwork &out) {
    if (!file) {
        return false;
    }

    /* 1. TagLib 2.x unified complexProperties("PICTURE") across all supported formats. */
    const auto pictures = file->complexProperties("PICTURE");
    const TagLib::VariantMap *best_map = nullptr;
    for (const auto &pic_map : pictures) {
        auto data_it = pic_map.find("data");
        if (data_it == pic_map.end()) {
            continue;
        }
        const TagLib::ByteVector bv = data_it->second.toByteVector();
        if (bv.isEmpty() || bv.size() > kMaxArtworkBytes) {
            continue;
        }
        if (!best_map) {
            best_map = &pic_map;
        }
        auto type_it = pic_map.find("pictureType");
        if (type_it != pic_map.end()) {
            std::string pt = to_lower_ascii(type_it->second.toString().to8Bit(true));
            if (pt.find("front") != std::string::npos) {
                best_map = &pic_map;
                break;
            }
        }
    }
    if (best_map) {
        out.data = best_map->find("data")->second.toByteVector();
        std::string hint;
        auto mime_it = best_map->find("mimeType");
        if (mime_it != best_map->end()) {
            hint = mime_it->second.toString().to8Bit(true);
        }
        out.mime = infer_mime_from_bytes(out.data, hint);
        out.found = true;
        return true;
    }

    /* 2. Format-specific fallbacks for FLAC, MP4, ID3v2 (MPEG/AIFF/WAV/DSF), Ogg, WavPack, APE. */
    if (auto *flac = dynamic_cast<TagLib::FLAC::File *>(file)) {
        if (pick_from_flac_pictures(flac->pictureList(), out)) return true;
        if (pick_from_id3v2(flac->ID3v2Tag(false), out)) return true;
    } else if (auto *mp4 = dynamic_cast<TagLib::MP4::File *>(file)) {
        if (auto *tag = mp4->tag()) {
            if (tag->contains("covr")) {
                auto covers = tag->item("covr").toCoverArtList();
                for (const auto &cover : covers) {
                    if (!cover.data().isEmpty() && cover.data().size() <= kMaxArtworkBytes) {
                        std::string mime;
                        switch (cover.format()) {
                        case TagLib::MP4::CoverArt::JPEG: mime = "image/jpeg"; break;
                        case TagLib::MP4::CoverArt::PNG:  mime = "image/png"; break;
                        case TagLib::MP4::CoverArt::BMP:  mime = "image/bmp"; break;
                        case TagLib::MP4::CoverArt::GIF:  mime = "image/gif"; break;
                        default: break;
                        }
                        out.data = cover.data();
                        out.mime = infer_mime_from_bytes(out.data, mime);
                        out.found = true;
                        return true;
                    }
                }
            }
        }
    } else if (auto *mpeg = dynamic_cast<TagLib::MPEG::File *>(file)) {
        if (pick_from_id3v2(mpeg->ID3v2Tag(false), out)) return true;
        if (pick_from_ape(mpeg->APETag(false), out)) return true;
    } else if (auto *vorbis = dynamic_cast<TagLib::Ogg::Vorbis::File *>(file)) {
        if (vorbis->tag() && pick_from_flac_pictures(vorbis->tag()->pictureList(), out)) return true;
    } else if (auto *opus = dynamic_cast<TagLib::Ogg::Opus::File *>(file)) {
        if (opus->tag() && pick_from_flac_pictures(opus->tag()->pictureList(), out)) return true;
    } else if (auto *ogg_flac = dynamic_cast<TagLib::Ogg::FLAC::File *>(file)) {
        if (ogg_flac->tag() && pick_from_flac_pictures(ogg_flac->tag()->pictureList(), out)) return true;
    } else if (auto *wv = dynamic_cast<TagLib::WavPack::File *>(file)) {
        if (pick_from_ape(wv->APETag(false), out)) return true;
    } else if (auto *ape = dynamic_cast<TagLib::APE::File *>(file)) {
        if (pick_from_ape(ape->APETag(false), out)) return true;
    } else if (auto *aiff = dynamic_cast<TagLib::RIFF::AIFF::File *>(file)) {
        if (aiff->hasID3v2Tag() && pick_from_id3v2(aiff->tag(), out)) return true;
    } else if (auto *wav = dynamic_cast<TagLib::RIFF::WAV::File *>(file)) {
        if (wav->hasID3v2Tag() && pick_from_id3v2(wav->ID3v2Tag(), out)) return true;
    } else if (auto *dsf = dynamic_cast<TagLib::DSF::File *>(file)) {
        if (pick_from_id3v2(dsf->tag(), out)) return true;
    }

    return false;
}

std::string extract_id3v2_lyrics(const TagLib::ID3v2::Tag *tag) {
    if (!tag) {
        return {};
    }
    const auto &map = tag->frameListMap();
    auto it = map.find("USLT");
    if (it != map.end()) {
        for (const auto *frame : it->second) {
            const auto *uslt = dynamic_cast<const TagLib::ID3v2::UnsynchronizedLyricsFrame *>(frame);
            if (uslt && !uslt->text().isEmpty()) {
                return uslt->text().to8Bit(true);
            }
        }
    }
    return {};
}

std::string extract_embedded_lyrics(TagLib::File *file, const TagLib::PropertyMap &props) {
    const char *prop_keys[] = {"LYRICS", "UNSYNCEDLYRICS", "LYRIC", "USLT"};
    for (const char *key : prop_keys) {
        auto it = props.find(key);
        if (it != props.end() && !it->second.isEmpty()) {
            std::string val = it->second.front().to8Bit(true);
            if (!trim_copy(val).empty()) {
                return val;
            }
        }
    }

    if (auto *mp4 = dynamic_cast<TagLib::MP4::File *>(file)) {
        if (auto *tag = mp4->tag()) {
            const TagLib::String lyr_key("\xA9lyr", TagLib::String::Latin1);
            if (tag->contains(lyr_key)) {
                auto list = tag->item(lyr_key).toStringList();
                if (!list.isEmpty()) {
                    return list.front().to8Bit(true);
                }
            }
        }
    } else if (auto *mpeg = dynamic_cast<TagLib::MPEG::File *>(file)) {
        std::string s = extract_id3v2_lyrics(mpeg->ID3v2Tag(false));
        if (!s.empty()) return s;
    } else if (auto *flac = dynamic_cast<TagLib::FLAC::File *>(file)) {
        std::string s = extract_id3v2_lyrics(flac->ID3v2Tag(false));
        if (!s.empty()) return s;
    } else if (auto *aiff = dynamic_cast<TagLib::RIFF::AIFF::File *>(file)) {
        if (aiff->hasID3v2Tag()) {
            std::string s = extract_id3v2_lyrics(aiff->tag());
            if (!s.empty()) return s;
        }
    } else if (auto *wav = dynamic_cast<TagLib::RIFF::WAV::File *>(file)) {
        if (wav->hasID3v2Tag()) {
            std::string s = extract_id3v2_lyrics(wav->ID3v2Tag());
            if (!s.empty()) return s;
        }
    } else if (auto *dsf = dynamic_cast<TagLib::DSF::File *>(file)) {
        std::string s = extract_id3v2_lyrics(dsf->tag());
        if (!s.empty()) return s;
    }

    return {};
}

std::string first_prop(const TagLib::PropertyMap &props, std::initializer_list<const char *> keys) {
    for (const char *k : keys) {
        auto it = props.find(k);
        if (it != props.end() && !it->second.isEmpty()) {
            std::string joined;
            for (const auto &v : it->second) {
                std::string s = trim_copy(v.to8Bit(true));
                if (s.empty()) continue;
                if (!joined.empty()) joined += "; ";
                joined += s;
            }
            if (!joined.empty()) {
                return joined;
            }
        }
    }
    return {};
}

void parse_number_pair(const std::string &raw, int32_t &out_num, int32_t &out_total) {
    if (raw.empty()) {
        return;
    }
    char *endptr = nullptr;
    long n = std::strtol(raw.c_str(), &endptr, 10);
    if (endptr != raw.c_str() && n > 0 && n <= 100000) {
        out_num = static_cast<int32_t>(n);
    }
    if (endptr) {
        const char *slash = std::strchr(endptr, '/');
        if (slash && slash[1] != '\0') {
            char *end2 = nullptr;
            long t = std::strtol(slash + 1, &end2, 10);
            if (end2 != slash + 1 && t > 0 && t <= 100000) {
                out_total = static_cast<int32_t>(t);
            }
        }
    }
}

int32_t parse_positive_int(const std::string &raw) {
    if (raw.empty()) {
        return 0;
    }
    char *endptr = nullptr;
    long n = std::strtol(raw.c_str(), &endptr, 10);
    if (endptr != raw.c_str() && n > 0 && n <= 100000) {
        return static_cast<int32_t>(n);
    }
    return 0;
}

void append_json_escaped(std::string &out, const std::string &s) {
    out.push_back('"');
    for (unsigned char c : s) {
        switch (c) {
        case '"':  out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\b': out += "\\b"; break;
        case '\f': out += "\\f"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
            if (c < 0x20) {
                char buf[7];
                std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned int>(c));
                out += buf;
            } else {
                out.push_back(static_cast<char>(c));
            }
            break;
        }
    }
    out.push_back('"');
}

std::string serialize_property_map_json(const TagLib::PropertyMap &props) {
    std::string json;
    json.reserve(512);
    json.push_back('{');
    bool first_key = true;
    for (const auto &entry : props) {
        std::string key = entry.first.to8Bit(true);
        if (key.empty() || entry.second.isEmpty()) {
            continue;
        }
        if (!first_key) {
            json.push_back(',');
        }
        first_key = false;
        append_json_escaped(json, key);
        json.push_back(':');
        json.push_back('[');
        bool first_val = true;
        for (const auto &val : entry.second) {
            if (!first_val) {
                json.push_back(',');
            }
            first_val = false;
            append_json_escaped(json, val.to8Bit(true));
        }
        json.push_back(']');
    }
    json.push_back('}');
    return json;
}

} /* namespace */

extern "C" {

FIDELUNE_META_EXPORT int32_t fidelune_meta_probe_file(
    const char *path,
    FideluneMetaResult *out_result) {
    if (!path || !out_result) {
        return -1;
    }
    std::memset(out_result, 0, sizeof(*out_result));

    try {
        TagLib::FileRef ref(path, true, TagLib::AudioProperties::Fast);
        if (ref.isNull() || !ref.file() || !ref.file()->isValid()) {
            out_result->ok = 0;
            out_result->error_code = -2;
            out_result->error_message = dup_cstr("TagLib failed to open or recognize audio file");
            return -2;
        }

        TagLib::File *file = ref.file();
        TagLib::PropertyMap props = file->properties();
        const TagLib::Tag *tag = ref.tag();

        std::string title = first_prop(props, {"TITLE"});
        if (title.empty() && tag && !tag->title().isEmpty()) {
            title = trim_copy(tag->title().to8Bit(true));
        }
        std::string artist = first_prop(props, {"ARTIST"});
        if (artist.empty() && tag && !tag->artist().isEmpty()) {
            artist = trim_copy(tag->artist().to8Bit(true));
        }
        std::string album = first_prop(props, {"ALBUM"});
        if (album.empty() && tag && !tag->album().isEmpty()) {
            album = trim_copy(tag->album().to8Bit(true));
        }
        std::string album_artist = first_prop(props, {"ALBUMARTIST", "ALBUM ARTIST", "BAND"});
        std::string composer = first_prop(props, {"COMPOSER"});
        std::string genre = first_prop(props, {"GENRE"});
        if (genre.empty() && tag && !tag->genre().isEmpty()) {
            genre = trim_copy(tag->genre().to8Bit(true));
        }
        std::string release_date = first_prop(props, {"DATE", "ORIGINALDATE", "YEAR", "RELEASETIME"});
        std::string record_label = first_prop(props, {"LABEL", "PUBLISHER", "ORGANIZATION"});
        std::string copyright_text = first_prop(props, {"COPYRIGHT"});
        std::string description = first_prop(props, {"DESCRIPTION", "COMMENT"});
        if (description.empty() && tag && !tag->comment().isEmpty()) {
            description = trim_copy(tag->comment().to8Bit(true));
        }

        int32_t track_num = 0;
        int32_t track_total = 0;
        parse_number_pair(first_prop(props, {"TRACKNUMBER"}), track_num, track_total);
        if (track_num == 0 && tag && tag->track() > 0) {
            track_num = static_cast<int32_t>(tag->track());
        }
        if (track_total == 0) {
            track_total = parse_positive_int(first_prop(props, {"TRACKTOTAL", "TOTALTRACKS"}));
        }

        int32_t disc_num = 0;
        int32_t disc_total = 0;
        parse_number_pair(first_prop(props, {"DISCNUMBER"}), disc_num, disc_total);
        if (disc_total == 0) {
            disc_total = parse_positive_int(first_prop(props, {"DISCTOTAL", "TOTALDISCS"}));
        }

        int32_t year = (tag && tag->year() > 0) ? static_cast<int32_t>(tag->year()) : 0;
        if (year == 0 && release_date.size() >= 4) {
            year = parse_positive_int(release_date.substr(0, 4));
        }

        std::string lyrics = extract_embedded_lyrics(file, props);
        std::string raw_json = serialize_property_map_json(props);

        if (const auto *ap = ref.audioProperties()) {
            out_result->duration_ms = ap->lengthInMilliseconds();
            out_result->bitrate_kbps = ap->bitrate();
            out_result->sample_rate = ap->sampleRate();
            out_result->channels = ap->channels();
        }

        ExtractedArtwork artwork;
        if (extract_primary_artwork(file, artwork) && artwork.found) {
            out_result->has_artwork = 1;
            out_result->artwork_bytes = static_cast<uint64_t>(artwork.data.size());
            out_result->artwork_mime = dup_cstr(artwork.mime);
            compute_sha256_hex(
                reinterpret_cast<const uint8_t *>(artwork.data.data()),
                static_cast<size_t>(artwork.data.size()),
                out_result->artwork_sha256);
        }

        out_result->title = dup_cstr(title);
        out_result->artist = dup_cstr(artist);
        out_result->album = dup_cstr(album);
        out_result->album_artist = dup_cstr(album_artist);
        out_result->composer = dup_cstr(composer);
        out_result->genre = dup_cstr(genre);
        out_result->release_date = dup_cstr(release_date);
        out_result->record_label = dup_cstr(record_label);
        out_result->copyright_text = dup_cstr(copyright_text);
        out_result->description = dup_cstr(description);
        if (!lyrics.empty()) {
            out_result->has_embedded_lyrics = 1;
            out_result->embedded_lyrics = dup_cstr(lyrics);
        }
        out_result->raw_tags_json = dup_cstr(raw_json);

        out_result->year = year;
        out_result->disc_number = disc_num;
        out_result->disc_total = disc_total;
        out_result->track_number = track_num;
        out_result->track_total = track_total;

        out_result->ok = 1;
        out_result->error_code = 0;
        return 0;
    } catch (const std::exception &ex) {
        fidelune_meta_free_result(out_result);
        out_result->ok = 0;
        out_result->error_code = -3;
        out_result->error_message = dup_cstr(ex.what());
        return -3;
    } catch (...) {
        fidelune_meta_free_result(out_result);
        out_result->ok = 0;
        out_result->error_code = -4;
        out_result->error_message = dup_cstr("unknown C++ exception in TagLib probe");
        return -4;
    }
}

FIDELUNE_META_EXPORT void fidelune_meta_free_result(FideluneMetaResult *result) {
    if (!result) {
        return;
    }
    std::free(result->error_message);
    std::free(result->title);
    std::free(result->artist);
    std::free(result->album);
    std::free(result->album_artist);
    std::free(result->composer);
    std::free(result->genre);
    std::free(result->release_date);
    std::free(result->record_label);
    std::free(result->copyright_text);
    std::free(result->description);
    std::free(result->embedded_lyrics);
    std::free(result->raw_tags_json);
    std::free(result->artwork_mime);
    std::memset(result, 0, sizeof(*result));
}

FIDELUNE_META_EXPORT int32_t fidelune_meta_extract_artwork(
    const char *path,
    uint8_t **out_bytes,
    size_t *out_len) {
    if (!path || !out_bytes || !out_len) {
        return -1;
    }
    *out_bytes = nullptr;
    *out_len = 0;

    try {
        TagLib::FileRef ref(path, false, TagLib::AudioProperties::Fast);
        if (ref.isNull() || !ref.file() || !ref.file()->isValid()) {
            return -2;
        }
        ExtractedArtwork artwork;
        if (!extract_primary_artwork(ref.file(), artwork) || !artwork.found || artwork.data.isEmpty()) {
            return 1; /* No embedded artwork */
        }
        size_t sz = static_cast<size_t>(artwork.data.size());
        auto *copy = static_cast<uint8_t *>(std::malloc(sz));
        if (!copy) {
            return -3;
        }
        std::memcpy(copy, artwork.data.data(), sz);
        *out_bytes = copy;
        *out_len = sz;
        return 0;
    } catch (...) {
        return -4;
    }
}

FIDELUNE_META_EXPORT void fidelune_meta_free_buffer(void *ptr) {
    std::free(ptr);
}

FIDELUNE_META_EXPORT int32_t fidelune_detect_charset(
    const uint8_t *bytes,
    size_t len,
    char *out_charset,
    size_t out_cap) {
    if (!out_charset || out_cap == 0) {
        return -1;
    }
    out_charset[0] = '\0';
    if (!bytes || len == 0) {
        return 1;
    }

    uchardet_t ud = uchardet_new();
    if (!ud) {
        return -2;
    }

    int handle_rc = uchardet_handle_data(ud, reinterpret_cast<const char *>(bytes), len);
    uchardet_data_end(ud);

    int32_t rc = 1;
    if (handle_rc == 0) {
        const char *detected = uchardet_get_charset(ud);
        if (detected && detected[0] != '\0') {
            std::snprintf(out_charset, out_cap, "%s", detected);
            rc = 0;
        }
    } else {
        rc = -3;
    }

    uchardet_delete(ud);
    return rc;
}

FIDELUNE_META_EXPORT uint32_t fidelune_meta_bridge_anchor(void) {
    static void *const volatile kKeepSymbols[] = {
        reinterpret_cast<void *>(&fidelune_meta_probe_file),
        reinterpret_cast<void *>(&fidelune_meta_free_result),
        reinterpret_cast<void *>(&fidelune_meta_extract_artwork),
        reinterpret_cast<void *>(&fidelune_meta_free_buffer),
        reinterpret_cast<void *>(&fidelune_detect_charset),
    };
    return kKeepSymbols[0] != nullptr ? FIDELUNE_META_ABI_VERSION : 0u;
}

} /* extern "C" */
