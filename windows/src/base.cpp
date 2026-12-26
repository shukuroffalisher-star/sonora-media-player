#include "base.h"

#include <shlobj.h>
#include <wincrypt.h>
#include <winhttp.h>

const vector<Language> languages = {
    {"ru", L"Русский"}, {"en", L"English"}, {"de", L"Deutsch"}, {"es", L"Español"}, {"fr", L"Français"}, {"it", L"Italiano"}, {"pt", L"Português"}, {"nl", L"Nederlands"}, {"pl", L"Polski"},
    {"uk", L"Українська"}, {"tr", L"Türkçe"}, {"ar", L"العربية"}, {"hi", L"हिन्दी"}, {"id", L"Bahasa Indonesia"}, {"vi", L"Tiếng Việt"}, {"ja", L"日本語"}, {"ko", L"한국어"}, {"zh", L"简体中文"}};
string wordsLanguage = "ru";
static std::map<wstring, wstring> words;
const wstring &T(const wstring &key) {
    auto k = words.find(key);
    return k == words.end() ? key : k->second;
}
wstring T(const wstring &key, const wstring &a, const wstring &b) {
    const wstring &s = T(key);
    wstring out;
    for (size_t i = 0; i < s.size(); i++) {
        size_t e = s[i] == L'{' ? s.find(L'}', i) : wstring::npos;
        if (e == wstring::npos) { out += s[i]; continue; }
        wstring name = s.substr(i + 1, e - i - 1);
        out += name == L"2" || name == L"faster" ? b : a;
        i = e;
    }
    return out;
}
bool setWords(const string &text) {
    Json j;
    if (!Json::parse(text, j) || j.type != Json::Object) return false;
    words.clear();
    for (auto &p : j.o) words[wide(p.first)] = wide(p.second.text());
    return true;
}
void loadWords(const string &want) {
    string code = want;
    if (code.empty()) {
        wchar_t b[20] = L"";
        GetLocaleInfoW(MAKELCID(GetUserDefaultUILanguage(), SORT_DEFAULT), LOCALE_SISO639LANGNAME, b, 20);
        code = utf8(b);
        if (code == "be" || code == "kk" || code == "ky" || code == "tg" || code == "uz") code = "ru";
    }
    bool known = false;
    for (auto &l : languages) known = known || code == l.code;
    if (!known) code = "en";
    wordsLanguage = code;
    if (code == "ru") return;
    wstring upper = wide(code);
    CharUpperBuffW(&upper[0], (DWORD)upper.size());
    HRSRC r = FindResourceW(nullptr, (L"LANG_" + upper).c_str(), (LPCWSTR)RT_RCDATA);
    HGLOBAL g = r ? LoadResource(nullptr, r) : nullptr;
    if (!g || !setWords(string((const char *)LockResource(g), SizeofResource(nullptr, r)))) wordsLanguage = "ru";
}

wstring wide(const string &s) {
    if (s.empty()) return L"";
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    wstring w(n, 0);
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), &w[0], n);
    return w;
}
string utf8(const wstring &w) {
    if (w.empty()) return "";
    int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), nullptr, 0, nullptr, nullptr);
    string s(n, 0);
    WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), &s[0], n, nullptr, nullptr);
    return s;
}
wstring lower(wstring s) {
    if (!s.empty()) CharLowerBuffW(&s[0], (DWORD)s.size());
    return s;
}
double now() {
    static double unit = [] { LARGE_INTEGER f; QueryPerformanceFrequency(&f); return 1.0 / (double)f.QuadPart; }();
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return (double)t.QuadPart * unit;
}
wstring clockText(double t) {
    long long s = std::isfinite(t) && t > 0 ? (long long)t : 0;
    wchar_t b[40];
    if (s >= 3600) swprintf(b, 40, L"%d:%02d:%02d", (int)(s / 3600), (int)(s / 60 % 60), (int)(s % 60));
    else swprintf(b, 40, L"%d:%02d", (int)(s / 60), (int)(s % 60));
    return b;
}
wstring shortNumber(double x) {
    wchar_t b[40];
    swprintf(b, 40, L"%g", x);
    return b;
}

wstring dataFolder() {
    static wstring folder = [] {
        wchar_t b[1024];
        DWORD n = GetEnvironmentVariableW(L"SONORA_HOME", b, 1024);
        wstring f;
        if (n > 0 && n < 1024) f = b;
        else {
            wchar_t p[MAX_PATH] = L"";
            SHGetFolderPathW(nullptr, CSIDL_APPDATA, nullptr, 0, p);
            f = wstring(p) + L"\\Sonora";
        }
        SHCreateDirectoryExW(nullptr, f.c_str(), nullptr);
        return f;
    }();
    return folder;
}
double fileSize(const wstring &p) {
    WIN32_FILE_ATTRIBUTE_DATA d;
    return GetFileAttributesExW(p.c_str(), GetFileExInfoStandard, &d) ? d.nFileSizeHigh * 4294967296.0 + d.nFileSizeLow : -1;
}
bool exists(const wstring &p) { return GetFileAttributesW(p.c_str()) != INVALID_FILE_ATTRIBUTES; }
bool readFile(const wstring &p, string &out) {
    HANDLE h = CreateFileW(p.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, 0, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    out.clear();
    char b[65536];
    DWORD n = 0;
    while (ReadFile(h, b, sizeof b, &n, nullptr) && n && out.size() < (64u << 20)) out.append(b, n);
    CloseHandle(h);
    return true;
}
bool writeFile(const wstring &p, const string &d) {
    wstring temp = p + L".new";
    HANDLE h = CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, 0, nullptr);
    if (h == INVALID_HANDLE_VALUE) return false;
    DWORD n = 0;
    bool ok = WriteFile(h, d.data(), (DWORD)d.size(), &n, nullptr) && n == d.size();
    CloseHandle(h);
    if (ok) ok = MoveFileExW(temp.c_str(), p.c_str(), MOVEFILE_REPLACE_EXISTING);
    if (!ok) DeleteFileW(temp.c_str());
    return ok;
}
wstring fileName(const wstring &p) {
    size_t i = p.find_last_of(L"\\/");
    return i == wstring::npos ? p : p.substr(i + 1);
}
wstring ending(const wstring &p) {
    wstring n = fileName(p);
    size_t i = n.rfind(L'.');
    return i == wstring::npos ? L"" : lower(n.substr(i + 1));
}

// JSON

const Json &Json::operator[](const char *key) const {
    static const Json none;
    for (auto &p : o) if (p.first == key) return p.second;
    return none;
}
void Json::set(const string &key, Json v) {
    type = Object;
    for (auto &p : o) if (p.first == key) { p.second = std::move(v); return; }
    o.emplace_back(key, std::move(v));
}
static void quote(string &out, const string &s) {
    out += '"';
    for (unsigned char c : s) {
        if (c == '"' || c == '\\') { out += '\\'; out += (char)c; }
        else if (c < 32) { char b[8]; snprintf(b, 8, "\\u%04x", c); out += b; }
        else out += (char)c;
    }
    out += '"';
}
static void dumpTo(string &out, const Json &j) {
    switch (j.type) {
    case Json::Null: out += "null"; break;
    case Json::Bool: out += j.b ? "true" : "false"; break;
    case Json::Number: {
        char b[40];
        snprintf(b, 40, "%.10g", std::isfinite(j.n) ? j.n : 0);
        for (char *c = b; *c; c++) if (*c == ',') *c = '.';
        out += b;
        break;
    }
    case Json::String: quote(out, j.s); break;
    case Json::Array:
        out += '[';
        for (size_t i = 0; i < j.a.size(); i++) { if (i) out += ','; dumpTo(out, j.a[i]); }
        out += ']';
        break;
    case Json::Object:
        out += '{';
        for (size_t i = 0; i < j.o.size(); i++) {
            if (i) out += ",\n";
            quote(out, j.o[i].first);
            out += ':';
            dumpTo(out, j.o[i].second);
        }
        out += '}';
    }
}
string Json::dump() const { string s; dumpTo(s, *this); return s; }

namespace {
struct Parser {
    const char *p, *end;
    int deep = 0;
    void space() { while (p < end && (*p == ' ' || *p == '\n' || *p == '\r' || *p == '\t')) p++; }
    bool word(const char *w) { size_t n = strlen(w); if ((size_t)(end - p) < n || memcmp(p, w, n)) return false; p += n; return true; }
    static void put(string &s, unsigned c) {
        if (c < 0x80) s += (char)c;
        else if (c < 0x800) { s += (char)(0xC0 | c >> 6); s += (char)(0x80 | (c & 63)); }
        else if (c < 0x10000) { s += (char)(0xE0 | c >> 12); s += (char)(0x80 | (c >> 6 & 63)); s += (char)(0x80 | (c & 63)); }
        else { s += (char)(0xF0 | c >> 18); s += (char)(0x80 | (c >> 12 & 63)); s += (char)(0x80 | (c >> 6 & 63)); s += (char)(0x80 | (c & 63)); }
    }
    bool hex(unsigned &c) {
        if (end - p < 4) return false;
        c = 0;
        for (int i = 0; i < 4; i++, p++) {
            int d = *p >= '0' && *p <= '9' ? *p - '0' : *p >= 'a' && *p <= 'f' ? *p - 'a' + 10 : *p >= 'A' && *p <= 'F' ? *p - 'A' + 10 : -1;
            if (d < 0) return false;
            c = c * 16 + d;
        }
        return true;
    }
    bool str(string &s) {
        if (p >= end || *p != '"') return false;
        for (p++; p < end && *p != '"'; p++) {
            if (*p != '\\') { s += *p; continue; }
            if (++p >= end) return false;
            switch (*p) {
            case 'n': s += '\n'; break;
            case 't': s += '\t'; break;
            case 'r': s += '\r'; break;
            case 'b': case 'f': break;
            case 'u': {
                unsigned c, d;
                p++;
                if (!hex(c)) return false;
                if (c >= 0xD800 && c < 0xDC00 && end - p > 6 && p[0] == '\\' && p[1] == 'u') {
                    p += 2;
                    if (!hex(d)) return false;
                    c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
                }
                put(s, c);
                p--;
                break;
            }
            default: s += *p;
            }
        }
        if (p >= end) return false;
        p++;
        return true;
    }
    bool value(Json &j) {
        space();
        if (p >= end || deep > 40) return false;
        if (*p == '"') { j.type = Json::String; return str(j.s); }
        if (word("true")) { j = Json(true); return true; }
        if (word("false")) { j = Json(false); return true; }
        if (word("null")) return true;
        if (*p == '[' || *p == '{') {
            bool map = *p++ == '{';
            j.type = map ? Json::Object : Json::Array;
            deep++;
            space();
            if (p < end && *p == (map ? '}' : ']')) { p++; deep--; return true; }
            for (;;) {
                string key;
                Json v;
                space();
                if (map) { if (!str(key)) return false; space(); if (p >= end || *p++ != ':') return false; }
                if (!value(v)) return false;
                if (map) j.o.emplace_back(std::move(key), std::move(v)); else j.a.push_back(std::move(v));
                space();
                if (p >= end) return false;
                char c = *p++;
                if (c == ',') continue;
                deep--;
                return c == (map ? '}' : ']');
            }
        }
        string n;
        while (p < end && strchr("+-0123456789.eE", *p) && n.size() < 40) n += *p++;
        if (n.empty()) return false;
        j.type = Json::Number;
        j.n = atof(n.c_str());
        return true;
    }
};
}
bool Json::parse(const string &text, Json &out) {
    Parser p{text.data(), text.data() + text.size()};
    if (text.compare(0, 3, "\xEF\xBB\xBF") == 0) p.p += 3;
    out = Json();
    if (!p.value(out)) return false;
    p.space();
    return p.p == p.end;
}

// сеть

string sha256(const wstring &file) {
    HANDLE h = CreateFileW(file.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    if (h == INVALID_HANDLE_VALUE) return "";
    HCRYPTPROV prov = 0;
    HCRYPTHASH hash = 0;
    string out;
    if (CryptAcquireContextW(&prov, nullptr, nullptr, PROV_RSA_AES, CRYPT_VERIFYCONTEXT) && CryptCreateHash(prov, CALG_SHA_256, 0, 0, &hash)) {
        vector<BYTE> b(1 << 18);
        DWORD n = 0;
        while (ReadFile(h, b.data(), (DWORD)b.size(), &n, nullptr) && n) CryptHashData(hash, b.data(), n, 0);
        BYTE d[32];
        DWORD size = 32;
        if (CryptGetHashParam(hash, HP_HASHVAL, d, &size, 0))
            for (BYTE x : d) { char t[3]; snprintf(t, 3, "%02x", x); out += t; }
    }
    if (hash) CryptDestroyHash(hash);
    if (prov) CryptReleaseContext(prov, 0);
    CloseHandle(h);
    return out;
}

int httpGet(const string &url, const std::function<bool(const char *, size_t)> &sink, const std::atomic<bool> *cancel) {
    wstring w = wide(url);
    URL_COMPONENTSW u = {};
    wchar_t host[300], path[4000];
    u.dwStructSize = sizeof u;
    u.lpszHostName = host, u.dwHostNameLength = 300;
    u.lpszUrlPath = path, u.dwUrlPathLength = 4000;
    if (!WinHttpCrackUrl(w.c_str(), 0, 0, &u)) return 0;
    HINTERNET s = WinHttpOpen(L"Sonora", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nullptr, nullptr, 0);
    if (!s) return 0;
    // Windows 7 сама TLS 1.2 не предлагает; самые новые системы лучше знают сами
    OSVERSIONINFOW v = {};
    v.dwOSVersionInfoSize = sizeof v;
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
    GetVersionExW(&v);
#pragma GCC diagnostic pop
    if (v.dwMajorVersion == 6 && v.dwMinorVersion < 3) {
        DWORD tls = 0x80 | 0x200 | 0x800;
        WinHttpSetOption(s, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof tls);
    }
    WinHttpSetTimeouts(s, 15000, 15000, 20000, 30000);
    int code = 0;
    HINTERNET c = WinHttpConnect(s, host, u.nPort, 0);
    HINTERNET r = c ? WinHttpOpenRequest(c, L"GET", path, nullptr, nullptr, nullptr, u.nScheme == INTERNET_SCHEME_HTTPS ? WINHTTP_FLAG_SECURE : 0) : nullptr;
    if (r && WinHttpSendRequest(r, L"Cache-Control: no-cache\r\n", (DWORD)-1, nullptr, 0, 0, 0) && WinHttpReceiveResponse(r, nullptr)) {
        DWORD status = 0, size = sizeof status;
        WinHttpQueryHeaders(r, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nullptr, &status, &size, nullptr);
        code = (int)status;
        vector<char> b(1 << 16);
        for (;;) {
            DWORD n = 0;
            if (cancel && *cancel) { code = 0; break; }
            if (!WinHttpReadData(r, b.data(), (DWORD)b.size(), &n)) { code = 0; break; }
            if (!n) break;
            if (code == 200 && !sink(b.data(), n)) { code = 0; break; }
        }
    }
    if (r) WinHttpCloseHandle(r);
    if (c) WinHttpCloseHandle(c);
    WinHttpCloseHandle(s);
    return code;
}

wstring fetchFile(const string &url, const wstring &to, double size, const string &sum, const std::function<void(double)> &progress, const std::atomic<bool> *cancel) {
    size_t cut = to.find_last_of(L'\\');
    if (cut != wstring::npos) SHCreateDirectoryExW(nullptr, to.substr(0, cut).c_str(), nullptr);
    wstring temp = to + L".part";
    HANDLE h = CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, 0, nullptr);
    if (h == INVALID_HANDLE_VALUE) return T(L"не удалось сохранить файл, проверьте место на диске");
    double got = 0, told = 0;
    bool full = false;
    int code = httpGet(url, [&](const char *d, size_t n) {
        DWORD w = 0;
        if (!WriteFile(h, d, (DWORD)n, &w, nullptr) || w != n) { full = true; return false; }
        got += (double)n;
        if (progress && now() - told > 0.1) { told = now(); progress(std::min(got / std::max(size, 1.0), 1.0)); }
        return true;
    }, cancel);
    CloseHandle(h);
    wstring trouble;
    if (cancel && *cancel) trouble = L"отмена";
    else if (full) trouble = T(L"не удалось сохранить файл, проверьте место на диске");
    else if (!code) trouble = T(L"файл не скачался, проверьте интернет");
    else if (code != 200) trouble = T(L"файл не скачался, сервер ответил {1}", std::to_wstring(code));
    else if (sha256(temp) != sum) trouble = T(L"файл повреждён, контрольная сумма не совпала");
    else if (!MoveFileExW(temp.c_str(), to.c_str(), MOVEFILE_REPLACE_EXISTING)) trouble = T(L"не удалось сохранить файл, проверьте место на диске");
    if (!trouble.empty()) DeleteFileW(temp.c_str());
    return trouble;
}

// ссылки

static bool starts(const string &s, const char *with) { return s.compare(0, strlen(with), with) == 0; }
static string low(string s) { for (char &c : s) if (c >= 'A' && c <= 'Z') c += 32; return s; }
static vector<string> split(const string &s, char by) {
    vector<string> out(1);
    for (char c : s) if (c == by) out.emplace_back(); else out.back() += c;
    return out;
}
bool isLink(const string &s) {
    string l = low(s.substr(0, 8));
    return starts(l, "http://") || starts(l, "https://") || starts(l, "rtmp://") || starts(l, "rtmps://");
}
Url::Url(const string &link) {
    size_t at = link.find("://");
    if (at == string::npos) return;
    string rest = split(link.substr(at + 3), '#')[0], tail;
    size_t q = rest.find('?');
    if (q != string::npos) { tail = rest.substr(q + 1); rest = rest.substr(0, q); }
    vector<string> parts = split(rest, '/');
    host = low(split(parts[0], ':')[0]);
    for (const char *w : {"www.", "m."}) if (starts(host, w)) host = host.substr(strlen(w));
    for (size_t i = 1; i < parts.size(); i++) if (!parts[i].empty()) path.push_back(parts[i]);
    for (auto &pair : split(tail, '&')) {
        size_t e = pair.find('=');
        if (e != string::npos) query.emplace(pair.substr(0, e), pair.substr(e + 1));
    }
    ok = !host.empty();
}
vector<string> findLinks(const string &text) {
    vector<string> out;
    string word;
    auto take = [&] {
        while (!word.empty() && strchr("<>\"'(),;", word.back())) word.pop_back();
        while (!word.empty() && strchr("<>\"'(),;", word[0])) word.erase(0, 1);
        if (isLink(word)) { if (Url(word).ok) out.push_back(word); }
        else if (word.find('/') != string::npos && word.find(':') == string::npos && word.find('\\') == string::npos) {
            string host = split(word, '/')[0];
            if (host.find('.') != string::npos && host[0] != '.' && host.back() != '.') out.push_back("https://" + word);
        }
        word.clear();
    };
    for (char c : text) if ((unsigned char)c <= 32) take(); else word += c;
    take();
    return out;
}
/// Номер попадает в страницу, поэтому только безопасные знаки.
static string safeId(const string &s) {
    if (s.empty() || s.size() >= 80) return "";
    for (char c : s) if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '-')) return "";
    return s;
}
int secondsIn(const string &s) {
    int total = 0, n = 0;
    for (char c : s) {
        if (c >= '0' && c <= '9') n = std::min(n * 10 + (c - '0'), 10000000);
        if (c == 'h') total += std::min(n, 100000) * 3600, n = 0;
        if (c == 'm') total += std::min(n, 1000000) * 60, n = 0;
    }
    return total + n;
}
Embed embed(const string &link) {
    Embed e;
    if (!isLink(link)) return e;
    Url u(link);
    if (!u.ok) return e;
    auto part = [&](size_t i) { return i < u.path.size() ? safeId(u.path[i]) : string(); };
    auto q = [&](const char *k) { auto i = u.query.find(k); return i == u.query.end() ? string() : i->second; };
    const string &h = u.host;
    if (h == "youtube.com" || h == "music.youtube.com" || h == "youtube-nocookie.com" || h == "youtu.be") {
        string first = part(0);
        if (h == "youtu.be") e.id = first;
        else if (first == "shorts" || first == "live" || first == "embed" || first == "v") e.id = part(1);
        else e.id = safeId(q("v"));
        e.list = safeId(q("list"));
        if (e.id.empty() && e.list.empty()) return e;
        e.kind = Embed::YouTube, e.service = "YouTube";
        e.start = secondsIn(q("t").empty() ? q("start") : q("t"));
    } else if (h == "vimeo.com" || h == "player.vimeo.com") {
        for (size_t i = 0; i < u.path.size(); i++) {
            const string &p = u.path[i];
            if (p.size() <= 4 || p.find_first_not_of("0123456789") != string::npos) continue;
            string secret = part(i + 1).empty() ? safeId(q("h")) : part(i + 1);
            e.kind = Embed::Vimeo, e.service = "Vimeo", e.id = p + (secret.empty() ? "" : "?h=" + secret);
            break;
        }
    } else if (h == "twitch.tv") {
        string first = part(0);
        if (first.empty()) return e;
        if (first == "videos" && !part(1).empty()) e.id = "video:\"" + part(1) + "\"";
        else if (first == "directory" || first == "videos" || first == "settings" || u.path.size() > 1) return e;
        else e.id = "channel:\"" + first + "\"";
        e.kind = Embed::Twitch, e.service = "Twitch";
    } else if (h == "soundcloud.com" && u.path.size() >= 2) {
        for (unsigned char c : link) {
            char b[4];
            if (isalnum(c) && c < 128) e.id += (char)c;
            else if (strchr("-_.", c)) e.id += (char)c;
            else { snprintf(b, 4, "%%%02X", c); e.id += b; }
        }
        e.kind = Embed::SoundCloud, e.service = "SoundCloud";
    } else if (h == "dailymotion.com" || h == "dai.ly") {
        string id = part(h == "dai.ly" ? 0 : 1);
        if (!id.empty()) e.kind = Embed::Frame, e.service = "Dailymotion", e.id = "https://geo.dailymotion.com/player.html?video=" + id;
    } else if (h == "rutube.ru") {
        for (auto &p : u.path)
            if (p.size() == 32 && !safeId(p).empty()) { e.kind = Embed::Frame, e.service = "Rutube", e.id = "https://rutube.ru/play/embed/" + p; break; }
    } else if (h == "vk.com" || h == "vkvideo.ru" || h == "vk.ru") {
        vector<string> all = u.path;
        all.push_back(q("z"));
        for (auto &p : all)
            for (const char *w : {"video", "clip"}) {
                if (!starts(p, w) || e.kind) continue;
                string both = split(p.substr(strlen(w)), '%')[0];
                size_t cut = both.find('_');
                if (cut == string::npos) continue;
                string owner = safeId(both.substr(0, cut)), video = safeId(both.substr(cut + 1));
                if (!owner.empty() && !video.empty())
                    e.kind = Embed::Frame, e.service = "VK Видео", e.id = "https://vkvideo.ru/video_ext.php?oid=" + owner + "&id=" + video + "&hd=2&autoplay=1";
            }
    }
    return e;
}
static string unescape(const string &s) {
    string out;
    for (size_t i = 0; i < s.size(); i++) {
        if (s[i] == '%' && i + 2 < s.size() && isxdigit((unsigned char)s[i + 1]) && isxdigit((unsigned char)s[i + 2])) {
            out += (char)strtol(s.substr(i + 1, 2).c_str(), nullptr, 16);
            i += 2;
        } else out += s[i] == '_' ? ' ' : s[i];
    }
    return out;
}
wstring linkTitle(const string &link) {
    Embed e = embed(link);
    if (e.kind) return T(L"Видео с {1}", wide(e.service));
    Url u(link);
    return !u.ok ? wide(link) : u.path.empty() ? wide(u.host) : wide(unescape(u.path.back()));
}
wstring linkHost(const string &link) {
    Embed e = embed(link);
    return wide(e.kind ? e.service : Url(link).host);
}

/// Страница с плеером сервиса. Управление лежит в `A`, `sonora()` отвечает, что сейчас происходит.
string embedPage(const Embed &e, double volume, double resume) {
    string js;
    if (e.kind == Embed::YouTube) {
        string list = e.list.empty() ? "" : ",listType:'playlist',list:'" + e.list + "'";
        string video = e.id.empty() ? "" : "videoId:'" + e.id + "',";
        js = "var P,E=0,F=" + std::to_string(resume > 0 ? (int)resume : e.start) + ";load('https://www.youtube.com/iframe_api');"
             "function onYouTubeIframeAPIReady(){P=new YT.Player('p',{width:'100%',height:'100%'," + video +
             "playerVars:{autoplay:1,playsinline:1,rel:0" + list + "},events:{onError:function(e){E=e.data},"
             "onStateChange:function(e){if(e.data==1&&F>0){var t=F;F=0;P.seekTo(t,true)}},onReady:function(){"
             "P.setVolume(V*100);P.playVideo();"
             "A={play:function(){P.playVideo()},pause:function(){P.pauseVideo()},seek:function(t){F=0;P.seekTo(t,true)},volume:function(v){v>0&&P.unMute();P.setVolume(v*100)},speed:function(v){P.setPlaybackRate(v)}};"
             "window.sonora=function(){var s=P.getPlayerState(),l=P.getPlaylist&&P.getPlaylist();"
             "return{p:s==1||s==3,t:F||P.getCurrentTime()||0,d:P.getDuration()||0,n:(P.getVideoData()||{}).title||'',l:!!(P.getVideoData()||{}).isLive,"
             "e:s==0&&!(l&&P.getPlaylistIndex()<l.length-1),x:E}}}}})}"
             "window.sonora=function(){return{x:E}};";
    } else if (e.kind == Embed::Vimeo) {
        js = "frame('https://player.vimeo.com/video/" + e.id + (e.id.find('?') == string::npos ? "?" : "&") + "autoplay=1');"
             "var S={};window.sonora=function(){return S};"
             "load('https://player.vimeo.com/api/player.js',function(){var P=new Vimeo.Player(document.querySelector('iframe'));"
             "A={play:function(){P.play()},pause:function(){P.pause()},seek:function(t){P.setCurrentTime(t)},volume:function(v){P.setVolume(v)},speed:function(v){P.setPlaybackRate(v)}};"
             "P.on('play',function(){S.p=true;S.e=false});P.on('pause',function(){S.p=false});P.on('ended',function(){S.p=false;S.e=true});"
             "P.on('timeupdate',function(o){S.t=o.seconds;S.d=o.duration});P.on('error',function(){if(!S.d)S.x=1});"
             "P.ready().then(function(){P.setVolume(V);P.getVideoTitle().then(function(n){S.n=n});P.getDuration().then(function(d){S.d=d})},function(){S.x=1})});";
    } else if (e.kind == Embed::Twitch) {
        js = "load('https://player.twitch.tv/js/embed/v1.js',function(){"
             "var P=new Twitch.Player('p',{width:'100%',height:'100%'," + e.id + ",parent:['local.sonora.player'],autoplay:true}),E=false;"
             "P.addEventListener(Twitch.Player.ENDED,function(){E=true});"
             "P.addEventListener(Twitch.Player.READY,function(){P.setMuted(false);P.setVolume(V);"
             "A={play:function(){E=false;P.play()},pause:function(){P.pause()},seek:function(t){P.seek(t)},volume:function(v){P.setVolume(v)}};"
             "window.sonora=function(){var d=P.getDuration();return{p:!P.isPaused(),t:P.getCurrentTime()||0,d:isFinite(d)?d:0,e:E}}})});"
             "window.sonora=function(){return{}};";
    } else if (e.kind == Embed::SoundCloud) {
        js = "frame('https://w.soundcloud.com/player/?url=" + e.id + "&auto_play=true&visual=true');"
             "var S={};window.sonora=function(){return S};"
             "load('https://w.soundcloud.com/player/api.js',function(){var P=SC.Widget(document.querySelector('iframe')),W=SC.Widget.Events;"
             "P.bind(W.READY,function(){P.setVolume(V*100);P.play();"
             "A={play:function(){P.play()},pause:function(){P.pause()},seek:function(t){P.seekTo(t*1000)},volume:function(v){P.setVolume(v*100)}}});"
             "P.bind(W.PLAY,function(){S.p=true;S.e=false;P.getDuration(function(d){S.d=d/1000});P.getCurrentSound(function(s){S.n=s?s.title:''})});"
             "P.bind(W.PAUSE,function(){S.p=false});P.bind(W.FINISH,function(){S.p=false;S.e=true});P.bind(W.ERROR,function(){S.x=1});"
             "P.bind(W.PLAY_PROGRESS,function(o){S.t=o.currentPosition/1000})});";
    } else {
        js = "frame('" + e.id + "');window.sonora=function(){return{u:1}};";
    }
    return "<!doctype html><meta charset=utf-8><meta name=referrer content=strict-origin-when-cross-origin>"
           "<style>html,body,#p,iframe{margin:0;width:100%;height:100%;border:0;background:#000;overflow:hidden}</style>"
           "<div id=p></div><script>var A={},V=" + Json(volume).dump() + ";"
           "function load(u,f){var s=document.createElement('script');s.src=u;s.onload=f;s.onerror=function(){window.sonora=function(){return{x:-1}}};document.head.appendChild(s)}"
           "function frame(u){var f=document.createElement('iframe');f.src=u;f.allow='autoplay; fullscreen; encrypted-media; picture-in-picture';f.allowFullscreen=true;document.getElementById('p').appendChild(f)}" +
           js + "</script>";
}

// файлы

static bool among(const wstring &e, const wchar_t *list) { return !e.empty() && wstring(list).find(L" " + e + L" ") != wstring::npos; }
bool isVideoFile(const wstring &p) {
    return among(ending(p), L" mp4 m4v mkv mov avi webm wmv flv ts m2ts mts mpg mpeg vob ogv 3gp asf rm rmvb divx f4v mxf y4m dv ");
}
bool isMediaFile(const wstring &p) {
    return isVideoFile(p) || among(ending(p), L" mp3 m4a aac flac wav ogg oga opus wma aiff aif ape wv mka mp2 ac3 eac3 dts tta tak mpc caf amr au spx m4b alac dsf dff ");
}
bool isPlaylistFile(const wstring &p) { return among(ending(p), L" m3u m3u8 pls "); }

bool newer(const string &a, const string &b) {
    auto x = split(a, '.'), y = split(b, '.');
    for (size_t i = 0; i < std::max(x.size(), y.size()); i++) {
        int m = i < x.size() ? atoi(x[i].c_str()) : 0, n = i < y.size() ? atoi(y[i].c_str()) : 0;
        if (m != n) return m > n;
    }
    return false;
}

string decodeText(const string &raw) {
    size_t n = raw.size();
    const unsigned char *b = (const unsigned char *)raw.data();
    if (n >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) return raw.substr(3);
    if (n >= 2 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF))) {
        wstring w;
        for (size_t i = 2; i + 1 < n; i += 2) w += (wchar_t)(b[0] == 0xFF ? b[i] | b[i + 1] << 8 : b[i] << 8 | b[i + 1]);
        return utf8(w);
    }
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, raw.data(), (int)n, nullptr, 0) || raw.empty()) return raw;
    UINT page = GetACP() == CP_UTF8 ? 1251 : GetACP();
    if (page == 1252) page = 1251;
    int m = MultiByteToWideChar(page, 0, raw.data(), (int)n, nullptr, 0);
    wstring w(m, 0);
    MultiByteToWideChar(page, 0, raw.data(), (int)n, &w[0], m);
    return utf8(w);
}

bool isPhotoFile(const wstring &p) {
    static const std::set<wstring> all = {L"jpg", L"jpeg", L"png", L"bmp", L"tif", L"tiff", L"gif", L"webp", L"heic", L"heif", L"avif"};
    return all.count(ending(p)) > 0;
}
void collect(const wstring &p, vector<string> &out, bool (*wanted)(const wstring &), int deep) {
    DWORD a = GetFileAttributesW(p.c_str());
    if (a != INVALID_FILE_ATTRIBUTES && a & FILE_ATTRIBUTE_DIRECTORY) {
        if (deep > 12) return;
        WIN32_FIND_DATAW d;
        HANDLE h = FindFirstFileW((p + L"\\*").c_str(), &d);
        if (h == INVALID_HANDLE_VALUE) return;
        vector<wstring> names;
        do {
            wstring n = d.cFileName;
            if (n != L"." && n != L".." && !(d.dwFileAttributes & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_REPARSE_POINT))) names.push_back(n);
        } while (FindNextFileW(h, &d));
        FindClose(h);
        // «Серия 2» раньше, чем «Серия 10»
        std::sort(names.begin(), names.end(), [](const wstring &x, const wstring &y) {
            return CompareStringW(LOCALE_USER_DEFAULT, NORM_IGNORECASE | 8 /* SORT_DIGITSASNUMBERS, Windows 7 */, x.c_str(), -1, y.c_str(), -1) == CSTR_LESS_THAN;
        });
        for (auto &n : names) collect(p + L"\\" + n, out, wanted, deep + 1);
    } else if (deep == 0 || wanted(p)) out.push_back(utf8(p));
}
