#include "ChevronPDF.h"
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFExc.hh>
#include <qpdf/global.hh>
#include <mutex>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <cmath>
#include <zlib.h>
#include <algorithm>
#include <charconv>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <vector>
#include <string>
#include <string_view>

namespace {
using Handle = QPDFObjectHandle;
using std::string;
using std::string_view;
using std::to_string;

struct Failure { int status; };
void require(bool ok, int status = C7PDFInvalid) {
    if (!ok) throw Failure{status};
}

// qpdf's limits and its failure count are process-global. This is the app's
// only qpdf entry point. Serialize the reader, including all error paths.
void configureLimits() {
    namespace limits = qpdf::global::limits;
    constexpr uint32_t decoded = 32 * 1024 * 1024;
    limits::parser_max_nesting(64);
    limits::parser_max_container_size(100000);
    limits::max_stream_filters(8);
    limits::dct_max_memory(decoded);
    limits::dct_max_progressive_scans(100);
    limits::flate_max_memory(decoded);
    limits::png_max_memory(decoded);
    limits::run_length_max_memory(decoded);
    limits::tiff_max_memory(decoded);
}

// qpdf owns all object and stream parsing. Its public API doesn't expose the
// last startxref offset needed for /Prev. Require a strict final footer.
size_t lastXref(string_view source) {
    auto trim = [&] {
        while (!source.empty() && string_view{" \r\n\t\f"}.find(source.back()) != string_view::npos)
            source.remove_suffix(1);
    };
    trim();
    require(source.ends_with("%%EOF"));
    source.remove_suffix(5);
    trim();
    size_t pos = source.find_last_not_of("0123456789");
    require(pos != string_view::npos && pos + 1 < source.size());
    size_t offset = 0;
    auto parsed = std::from_chars(source.data() + pos + 1, source.data() + source.size(), offset);
    require(parsed.ec == std::errc{} && offset > 0 && offset < pos);
    source = source.substr(0, pos + 1);
    trim();
    require(source.ends_with("startxref"));
    return offset;
}

// Validate the outer CMS ContentInfo and padding. Signature trust and the
// authenticated message digest are independent of this structural preflight.
bool signedData(string_view bytes) {
    auto getSequence = [&](uint8_t tag) {
        if (bytes.size() < 2 || uint8_t(bytes[0]) != tag) return false;
        size_t length = uint8_t(bytes[1]);
        bytes.remove_prefix(2);
        if (length >= 128) {
            size_t count = length - 128;
            if (count < 1 || count > 3 || bytes.size() < count || bytes.front() == 0) return false;
            length = 0;
            while (count--) {
                length = length * 256 + uint8_t(bytes.front());
                bytes.remove_prefix(1);
            }
            if (length < 128) return false;
        }
        if (length == 0 || length > bytes.size()) return false;
        if (tag == 0x30 && bytes.find_first_not_of('\0', length) != string_view::npos) return false;
        if (tag == 0xa0 && length != bytes.size()) return false;
        bytes = bytes.substr(0, length);
        return true;
    };
    constexpr string_view oid = "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x07\x02";
    if (!getSequence(0x30) || !bytes.starts_with(oid)) return false;
    bytes.remove_prefix(oid.size());
    return getSequence(0xa0) && getSequence(0x30) && bytes.front() == 0x02;
}

void eligible(bool condition) { require(condition, C7PDFSignedOrForm); }

// Only completed approval signatures and document timestamps in flat terminal
// fields are writable. The desktop engine timestamps a document before signing.
// A separate widget child can point back to its field. Never copy or replace
// signature values, appearance streams or previously signed page content.
struct PriorSignatures {
    std::set<QPDFObjGen> fields, widgets, signatures;
    std::set<string> names;
    std::map<size_t, size_t> revisions;
    int catalog = 0;

    static void add(std::set<QPDFObjGen>& ids, Handle object) {
        eligible(object.isIndirect() && object.isDictionary() &&
                 ids.insert(object.getObjGen()).second);
    }

    void checkSlot(Handle sig, string_view source) {
        auto range = sig.getKey("/ByteRange");
        auto contents = sig.getKey("/Contents");
        eligible(range.isArray() && range.getArrayNItems() == 4 && !range.isIndirect() &&
                 contents.isString() && !contents.isIndirect());
        auto number = [&](int i) {
            auto item = range.getArrayItem(i);
            eligible(item.isInteger() && !item.isIndirect() && item.getIntValue() >= 0 &&
                     size_t(item.getIntValue()) <= source.size());
            return size_t(item.getIntValue());
        };
        size_t start = number(1), after = number(2), end = after + number(3);
        eligible(number(0) == 0 && start > 0 && after > start + 2 && end > after &&
                 end <= source.size() && after - start <= 2 * 1024 * 1024 &&
                 contents.getParsedOffset() == qpdf_offset_t(start) &&
                 source[start] == '<' && source[after - 1] == '>');
        auto cms = contents.getStringValue();
        // The entire omitted region must be precisely the parsed hex string.
        eligible(after - start == 2 * cms.size() + 2 && signedData(cms));
        eligible(lastXref(source.substr(0, end)) > after && revisions.emplace(end, start).second);
    }

    void read(Handle root, string_view source, QPDF& pdf) {
        auto form = root.getKey("/AcroForm");
        if (form.isNull()) return;
        catalog = root.getObjectID();
        eligible(form.isDictionary() && !form.hasKey("/CO") && !form.hasKey("/XFA"));
        auto appearances = form.getKey("/NeedAppearances");
        eligible(appearances.isNull() || (appearances.isBool() && !appearances.getBoolValue()));
        auto flags = form.getKey("/SigFlags");
        eligible(flags.isNull() || (flags.isInteger() && flags.getIntValue() >= 0 &&
                                    flags.getIntValue() <= 3));
        auto list = form.getKey("/Fields");
        eligible(list.isArray() && list.getArrayNItems() > 0 && list.getArrayNItems() <= 64);
        auto const& table = pdf.getXRefTable();
        for (int i = 0; i < list.getArrayNItems(); ++i) {
            auto field = list.getArrayItem(i);
            add(fields, field);
            auto name = field.getKey("/T");
            eligible(field.getKey("/FT").isNameAndEquals("/Sig") && !field.hasKey("/Parent") &&
                     name.isString() && name.getStringValue().size() <= 1024);
            auto title = name.getUTF8Value();
            eligible(!title.empty() && title.find('.') == string::npos && names.insert(title).second);
            auto kids = field.getKey("/Kids");
            if (field.getKey("/Subtype").isNameAndEquals("/Widget")) {
                eligible(kids.isNull());
                add(widgets, field);
            } else {
                eligible(!field.hasKey("/Subtype"));
                if (!kids.isNull()) {
                    eligible(kids.isArray() && kids.getArrayNItems() > 0 && kids.getArrayNItems() <= 64);
                    for (int j = 0; j < kids.getArrayNItems(); ++j) {
                        auto kid = kids.getArrayItem(j);
                        add(widgets, kid);
                        eligible(kid.getKey("/Subtype").isNameAndEquals("/Widget") &&
                                 kid.getKey("/Parent").isSameObjectAs(field) && !kid.hasKey("/Kids") &&
                                 !kid.hasKey("/V") && !kid.hasKey("/FT"));
                    }
                }
            }
            auto sig = field.getKey("/V");
            add(signatures, sig);
            auto type = sig.getKey("/Type");
            auto filter = sig.getKey("/SubFilter");
            auto entry = table.find(sig.getObjGen());
            bool approval = (type.isNull() || type.isNameAndEquals("/Sig")) &&
                            (filter.isNameAndEquals("/ETSI.CAdES.detached") ||
                             filter.isNameAndEquals("/adbe.pkcs7.detached"));
            bool stamp = type.isNameAndEquals("/DocTimeStamp") && filter.isNameAndEquals("/ETSI.RFC3161");
            eligible((approval || stamp) &&
                     !sig.hasKey("/Reference") && entry != table.end() && entry->second.getType() == 1);
            checkSlot(sig, source);
        }
        size_t previous = 0;
        for (auto [end, start] : revisions) {
            eligible(previous <= start);
            previous = end;
        }
        eligible(source.find_first_not_of(" \t\r\n\f", previous) == string_view::npos);
    }

    string nextName() const {
        string name = "Chevron7";
        for (int i = 2; names.contains(name); ++i) name = "Chevron7-" + to_string(i);
        return name;
    }
};

// The web or an e-mail address. A link there changes nothing on the page, has to be tapped, and the reader
// does not follow it. Word processors write "www." addresses without a scheme.
bool isWeb(Handle address) {
    if (!address.isString()) return false;
    auto target = address.getStringValue();
    for (auto& c : target) if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
    for (string_view start : {"https://", "http://", "mailto:"})
        if (target.starts_with(start)) return true;
    // "www.app:" would be a scheme.
    return target.starts_with("www.") && target.substr(0, target.find_first_of("/?#")).find(':') == string::npos;
}

// Inspect every object, including those hidden in object streams. During
// read-only inspection prior is null and approval is never implied.
// Only descend into direct children, never follow PDF reference cycles.
void checkStatic(Handle obj, size_t depth, size_t& budget, const PriorSignatures *prior) {
    require(depth <= 64 && budget > 0, C7PDFLimit);
    --budget;
    if (depth && obj.isIndirect()) return;
    if (obj.isStream()) obj = obj.getDict();
    if (obj.isArray()) {
        auto n = obj.getArrayNItems();
        require(n <= 100000, C7PDFLimit);
        for (int i = 0; i < n; ++i) checkStatic(obj.getArrayItem(i), depth + 1, budget, prior);
        return;
    }
    if (!obj.isDictionary()) return;
    auto type = obj.getKey("/Type");
    auto subtype = obj.getKey("/Subtype");
    auto action = obj.getKey("/S");
    if (prior) {
        auto id = obj.getObjGen();
        if (type.isNameAndEquals("/Sig") || type.isNameAndEquals("/DocTimeStamp") || obj.hasKey("/ByteRange"))
            eligible(prior->signatures.contains(id));
        if (obj.getKey("/FT").isNameAndEquals("/Sig")) eligible(prior->fields.contains(id));
        if (subtype.isNameAndEquals("/Widget")) eligible(prior->widgets.contains(id));
        eligible(!type.isNameAndEquals("/SigFieldLock"));
    }
    require(!type.isNameAndEquals("/EmbeddedFile") && !type.isNameAndEquals("/Filespec") &&
            !subtype.isNameAndEquals("/RichMedia") && !subtype.isNameAndEquals("/Screen") &&
            !subtype.isNameAndEquals("/FileAttachment") && !subtype.isNameAndEquals("/Movie") &&
            !subtype.isNameAndEquals("/3D") && !subtype.isNameAndEquals("/Sound"), C7PDFActive);
    if (action.isName()) {
        for (auto name : {"/JavaScript", "/Launch", "/SubmitForm", "/ResetForm", "/ImportData",
                          "/Rendition", "/Movie", "/Sound", "/GoToE", "/GoToR", "/Hide",
                          "/SetOCGState", "/GoTo3DView", "/Thread", "/Trans", "/Named"})
            require(action.getName() != name, C7PDFActive);
    }
    bool link = action.isNameAndEquals("/URI");
    if (link) require(isWeb(obj.getKey("/URI")), C7PDFActive);
    if (type.isNameAndEquals("/Action"))
        require(link || action.isNameAndEquals("/GoTo"), C7PDFActive);
    for (auto const& [key, value] : obj.getDictAsMap()) {
        require(key != "/XFA", C7PDFSignedOrForm);
        if (prior) {
            if (key == "/AcroForm" || key == "/DSS")
                eligible(prior->catalog != 0 && obj.getObjectID() == prior->catalog);
            eligible(key != "/Perms" && key != "/DocMDP" && key != "/FieldMDP" &&
                     key != "/Lock" && key != "/TransformMethod");
        }
        require(key != "/JS" && key != "/JavaScript" && key != "/AA" &&
                key != "/EmbeddedFiles" && key != "/AF" && key != "/RichMediaContent" &&
                key != "/OCProperties", C7PDFActive);
        if (key == "/OpenAction") require(value.isArray(), C7PDFActive);
        // The catalog's base address, in front of every link without a scheme.
        if (key == "/URI" && value.isDictionary() && value.hasKey("/Base"))
            require(isWeb(value.getKey("/Base")), C7PDFActive);
        checkStatic(value, depth + 1, budget, prior);
    }
}

string ref(int num, int gen = 0) {
    return to_string(num) + " " + to_string(gen) + " R";
}
string reference(Handle object) {
    require(object.isIndirect() && object.getObjectID() > 0);
    return ref(object.getObjectID(), object.getGeneration());
}
string withEntry(Handle dictionary, string const& entry) {
    auto text = dictionary.unparseResolved();
    require(text.starts_with("<<") && text.ends_with(">>"));
    text.resize(text.size() - 2);
    return text + " " + entry + " >>";
}
string padded(size_t number, size_t width) {
    auto s = to_string(number);
    require(s.size() <= width);
    return string(width - s.size(), '0') + s;
}

// Create only incremental changed objects. The page content streams and the
// entire original byte sequence are retained exactly, including their offsets.
struct Revision {
    string bytes;
    size_t gap = 0, priorCount = 0, pageCount = 0;
    std::map<int, std::pair<size_t, int>> entries;

    // Place a soft-masked ink image above existing content in a separate
    // revision. Override inherited resources only for the selected page.
    void addInk(const C7Ink& ink, Handle page, int first, auto begin) {
        require(ink.width && ink.height && ink.width <= 1024 && ink.height <= 1024 &&
                ink.alpha && ink.count == ink.width * ink.height);
        string matrix;
        for (double v : {ink.a, ink.b, ink.c, ink.d, ink.x, ink.y}) {
            require(std::isfinite(v) && std::abs(v) < 1e7);
            matrix += to_string(v) + " ";
        }
        QPDFPageObjectHelper helper(page);
        auto resources = helper.getAttribute("/Resources", false);
        if (resources.isNull()) resources = Handle::newDictionary();
        require(resources.isDictionary());
        resources = resources.shallowCopy();
        auto images = resources.getKey("/XObject");
        if (images.isNull()) images = Handle::newDictionary();
        require(images.isDictionary());
        string name = "/C7Ink";
        for (int i = 1; images.hasKey(name); ++i) name = "/C7Ink" + to_string(i);
        resources.removeKey("/XObject");
        string contents = "[" + ref(first);
        for (auto stream : helper.getPageContents()) contents += " " + reference(stream);
        contents += " " + ref(first + 1) + "]";
        auto copy = page.shallowCopy();
        copy.removeKey("/Resources");
        copy.removeKey("/Contents");
        begin(page.getObjectID(), page.getGeneration());
        auto objects = withEntry(images, name + " " + ref(first + 2));
        bytes += withEntry(copy, "/Contents " + contents + " /Resources " +
                           withEntry(resources, "/XObject " + objects)) + "\nendobj\n";
        auto stream = [&](int id, string const& fields, string const& data) {
            begin(id);
            bytes += "<< " + fields + " /Length " + to_string(data.size()) +
                     " >>\nstream\n" + data + "\nendstream\nendobj\n";
        };
        stream(first, "", "q\n");
        stream(first + 1, "", "\nQ\nq\n" + matrix + "cm " + name + " Do\nQ\n");
        string image = "/Type /XObject /Subtype /Image /BitsPerComponent 8"
                       " /Width " + to_string(ink.width) + " /Height " + to_string(ink.height) +
                       " /Filter /FlateDecode";
        auto deflatePixels = [](const uint8_t *pixels, size_t count) {
            uLongf length = compressBound(count);
            string compressed(length, 0);
            require(compress2(reinterpret_cast<Bytef*>(compressed.data()), &length,
                              pixels, count, Z_BEST_SPEED) == Z_OK);
            compressed.resize(length);
            return compressed;
        };
        std::vector<uint8_t> rgb(ink.count * 3);
        for (size_t i = 0; i < rgb.size(); i += 3) {
            rgb[i] = ink.red;
            rgb[i + 1] = ink.green;
            rgb[i + 2] = ink.blue;
        }
        stream(first + 2, image + " /ColorSpace /DeviceRGB /SMask " + ref(first + 3),
               deflatePixels(rgb.data(), rgb.size()));
        stream(first + 3, image + " /ColorSpace /DeviceGray", deflatePixels(ink.alpha, ink.count));
    }

    Revision(string_view source, string const& date, const C7Ink *ink, int mode) {
        auto prev = lastXref(source);
        auto n = source.size();
        QPDF pdf;
        pdf.setSuppressWarnings(true);
        pdf.setMaxWarnings(1);
        pdf.setAttemptRecovery(false);
        pdf.processMemoryFile("PDF", source.data(), n);
        auto trailer = pdf.getTrailer();
        require(!pdf.isEncrypted() && !trailer.hasKey("/Encrypt"), C7PDFProtected);
        auto size = trailer.getKey("/Size");
        require(size.isInteger() && size.getIntValue() >= 3);
        require(size.getIntValue() <= 100000, C7PDFLimit);
        int field = size.getIntValueAsInt();
        int sig = field + 1;
        auto table = pdf.getXRefTable();
        require(!table.empty() && table.rbegin()->first.getObj() < field);
        auto root = pdf.getRoot();
        require(root.isDictionary() && root.isIndirect() &&
                root.getKey("/Type").isNameAndEquals("/Catalog"));
        auto const& pages = pdf.getAllPages();
        require(!pages.empty() && pages.size() <= 1000, C7PDFLimit);
        pageCount = pages.size();
        PriorSignatures prior;
        if (mode == C7PDFMayAppend) prior.read(root, source, pdf);
        priorCount = prior.signatures.size();
        size_t budget = 1000000;
        for (auto& obj : pdf.getAllObjects())
            checkStatic(obj, 0, budget, mode == C7PDFInspect ? nullptr : &prior);
        require(!pdf.anyWarnings());
        if (mode == C7PDFInspect) return;
        require(!ink || ink->page < pages.size());
        auto page = pages[ink ? ink->page : 0];
        require(page.isDictionary() && page.isIndirect() &&
                page.getKey("/Type").isNameAndEquals("/Page"));
        require(!pdf.anyWarnings());

        auto begin = [&](int id, int generation = 0) {
            require(id > 0 && generation >= 0 && generation < 65535);
            require(entries.emplace(id, std::pair{n + bytes.size(), generation}).second);
            bytes += to_string(id) + " " + to_string(generation) + " obj\n";
        };
        bytes = "\n";
        size_t ranges = 0;
        if (ink) {
            // Soft masks require PDF 1.4. Upgrade the effective version via
            // the catalog while preserving the original header verbatim.
            auto version = root.getKey("/Version");
            if (pdf.getPDFVersion() < "1.4" && (version.isNull() ||
                (version.isName() && version.getName() < "/1.4"))) {
                begin(root.getObjectID(), root.getGeneration());
                auto updated = root.shallowCopy();
                updated.replaceKey("/Version", Handle::newName("/1.4"));
                bytes += updated.unparseResolved() + "\nendobj\n";
            }
            addInk(*ink, page, field, begin);
        } else {
            if (priorCount == 0) {
                begin(root.getObjectID(), root.getGeneration());
                bytes += withEntry(root, "/AcroForm << /SigFlags 3 /Fields [" + ref(field) + "] >>") + "\nendobj\n";
            } else {
                auto form = root.getKey("/AcroForm");
                auto previous = form.getKey("/Fields");
                string fields = "[";
                for (int i = 0; i < previous.getArrayNItems(); ++i)
                    fields += reference(previous.getArrayItem(i)) + " ";
                fields += ref(field) + "]";
                auto updated = form.shallowCopy();
                updated.removeKey("/Fields");
                updated.replaceKey("/SigFlags", Handle::newInteger(3));
                string newForm = withEntry(updated, "/Fields " + fields);
                if (form.isIndirect()) {
                    begin(form.getObjectID(), form.getGeneration());
                    bytes += newForm + "\nendobj\n";
                } else {
                    auto catalog = root.shallowCopy();
                    catalog.removeKey("/AcroForm");
                    begin(root.getObjectID(), root.getGeneration());
                    bytes += withEntry(catalog, "/AcroForm " + newForm) + "\nendobj\n";
                }
            }
            begin(page.getObjectID(), page.getGeneration());
            auto annots = page.getKey("/Annots");
            string items = "[";
            if (!annots.isNull()) {
                require(annots.isArray());
                for (int i = 0; i < annots.getArrayNItems(); ++i)
                    items += annots.getArrayItem(i).unparse() + " ";
            }
            auto copy = page.shallowCopy();
            copy.removeKey("/Annots");
            bytes += withEntry(copy, "/Annots " + items + ref(field) + "]") + "\nendobj\n";
            begin(field);
            bytes += "<< /Type /Annot /Subtype /Widget /FT /Sig /T (" + prior.nextName() + ") /F 132"
                     " /Rect [0 0 0 0] /P " + reference(page) + " /V " + ref(sig) + " >>\nendobj\n";
            begin(sig);
            bytes += "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /ETSI.CAdES.detached"
                     " /M (D:" + date + "Z) /ByteRange [0 ";
            ranges = bytes.size();
            bytes += "0000000000 0000000000 0000000000] /Contents ";
            gap = bytes.size();
            bytes += "<" + string(C7PDFCapacity * 2, '0') + "> >>\nendobj\n";
        }
        int last = ink ? field + 3 : sig;
        auto xref = n + bytes.size();
        // Core Graphics rejects some mixed tables and streams when following
        // /Prev, even when qpdf accepts them. Preserve the source xref style.
        const bool stream = !source.substr(prev).starts_with("xref");
        string trailerFields = " /Size " + to_string(last + (stream ? 2 : 1))
            + " /Root " + reference(root) + " /Prev " + to_string(prev);
        for (auto key : {"/Info", "/ID"}) {
            auto item = trailer.getKey(key);
            if (!item.isNull()) trailerFields += " " + string(key) + " " + item.unparse();
        }
        require(!pdf.anyWarnings());
        if (stream) {
            begin(last + 1);
            string index;
            string payload;
            auto appendBytes = [&](size_t value, int width) {
                for (int i = width - 1; i >= 0; --i)
                    payload.push_back(static_cast<char>((value >> (i * 8)) & 0xff));
            };
            for (auto const& [id, entry] : entries) {
                index += to_string(id) + " 1 ";
                appendBytes(1, 1);
                appendBytes(entry.first, 4);
                appendBytes(entry.second, 2);
            }
            bytes += "<< /Type /XRef /W [1 4 2] /Index [" + index + "] /Length "
                     + to_string(payload.size()) + trailerFields + " >>\nstream\n"
                     + payload + "\nendstream\nendobj\n";
        } else {
            bytes += "xref\n";
            for (auto const& [id, entry] : entries) {
                bytes += to_string(id) + " 1\n" + padded(entry.first, 10)
                         + " " + padded(entry.second, 5) + " n \n";
            }
            bytes += "trailer\n<<" + trailerFields + " >>\n";
        }
        if (ink) bytes += "%Chevron7-ink";
        else bytes += string(priorCount ? "%Chevron7-2 " : "%Chevron7-1 ") + to_string(n) + " " + date;
        bytes += "\nstartxref\n" + to_string(xref) + "\n%%EOF\n";
        auto end = gap + C7PDFCapacity * 2 + 2;
        if (!ink) bytes.replace(ranges, 32, padded(n + gap, 10) + " " + padded(n + end, 10)
                      + " " + padded(bytes.size() - end, 10));
        require(bytes.size() <= 2 * 1024 * 1024, C7PDFLimit);
    }
};
}

int C7PreparePDF(const uint8_t *source, size_t count, const char *utc, const C7Ink *ink,
                 int mode, uint8_t **suffix, size_t *length, size_t *gapOffset,
                 size_t *priorSignatures, size_t *pageCount) {
    try {
        require(source && utc && suffix && length && gapOffset && priorSignatures && pageCount);
        require((mode == C7PDFSingle || mode == C7PDFMayAppend || mode == C7PDFInspect) &&
                (!ink || mode == C7PDFSingle));
        require(count > 8 && count <= 32 * 1024 * 1024, C7PDFLimit);
        string_view bytes{reinterpret_cast<const char*>(source), count};
        require(bytes.starts_with("%PDF-"));
        string date{utc};
        require(date.size() == 14 && date.find_first_not_of("0123456789") == string::npos);
        static std::mutex reader;
        std::lock_guard lock(reader);
        configureLimits();
        const auto limitErrors = qpdf::global::limit_errors();
        Revision revision(bytes, date, ink, mode);
        require(limitErrors == qpdf::global::limit_errors(), C7PDFLimit);
        *priorSignatures = revision.priorCount;
        *pageCount = revision.pageCount;
        if (mode == C7PDFInspect) return C7PDFSuccess;
        auto buffer = static_cast<uint8_t*>(std::malloc(revision.bytes.size()));
        require(buffer != nullptr, C7PDFLimit);
        std::memcpy(buffer, revision.bytes.data(), revision.bytes.size());
        *suffix = buffer;
        *length = revision.bytes.size();
        *gapOffset = revision.gap;
        return C7PDFSuccess;
    } catch (Failure const& f) {
        return f.status;
    } catch (QPDFExc const& e) {
        return e.getErrorCode() == qpdf_e_password ? C7PDFProtected : C7PDFInvalid;
    } catch (...) {
        // Keep parser diagnostics and all PDF bytes out of application logs.
        return C7PDFInvalid;
    }
}
