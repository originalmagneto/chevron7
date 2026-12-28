package digital.slovensko.autogram.core.eforms;

import static digital.slovensko.autogram.core.AutogramMimeType.isXDC;
import static digital.slovensko.autogram.core.eforms.EFormUtils.getEformXmlFromXdcDocument;
import static digital.slovensko.autogram.core.eforms.EFormUtils.getXmlFromDocument;

import java.io.StringReader;
import java.io.StringWriter;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Optional;
import java.util.Set;
import java.util.regex.Pattern;

import javax.xml.transform.OutputKeys;
import javax.xml.transform.dom.DOMResult;
import javax.xml.transform.dom.DOMSource;
import javax.xml.transform.stream.StreamResult;

import org.w3c.dom.Attr;
import org.w3c.dom.Document;
import org.w3c.dom.Element;
import org.w3c.dom.Node;
import org.xml.sax.InputSource;
import org.xml.sax.SAXException;

import digital.slovensko.autogram.core.errors.UnknownEformException;
import digital.slovensko.autogram.util.XMLUtils;
import eu.europa.esig.dss.model.DSSDocument;
import eu.europa.esig.dss.model.InMemoryDocument;

/**
 * A tax form as the financial administration draws it, for reading before signing.
 *
 * <p>The transformation a tax form's signature references writes plain text, for the VAT ledger
 * statement little more than "name = value". The forms registry carries a second one for most
 * forms, {@code x-xslt-ro}, which draws the filled form as a page. It is only ever shown: what
 * is signed and which transformation the signature names stay untouched.
 *
 * <p>The page may lag behind the form's data: the 2025 VAT ledger statement lists 2025 as the
 * only year, so a 2026 statement shows an empty year. Every value of the data the page does
 * not show is therefore named in {@link Page#omitted()}.
 */
public final class FsFormPage {
    /** @param omitted "name: value" of the form's data that the page does not show */
    public record Page(String html, List<String> omitted) {
    }

    private static final Pattern LAYOUT_PATH = Pattern.compile("(Content/)[A-Za-z0-9._-]+\\.xslt?");
    private static final Pattern STYLESHEET_PATH = Pattern.compile("Styles/[A-Za-z0-9_-][A-Za-z0-9._-]*\\.css");
    /** The registry's layouts declare exactly this one entity; the secure parser takes no DOCTYPE. */
    private static final Pattern NBSP_DOCTYPE = Pattern.compile(
            "<!DOCTYPE\\s+xsl:stylesheet\\s*\\[\\s*<!ENTITY\\s+nbsp\\s+\"&#(?:x[aA]0|160);\"\\s*>\\s*]\\s*>");
    /** How the financial administration's own site names a form: slug and version, not the registry's identifier. */
    private static final Pattern PORTAL_IDENTIFIER = Pattern.compile(
            "https?://(?:ekr|pfseform)\\.financnasprava\\.sk/xdc/([A-Za-z0-9_-]+)/([0-9]+(?:\\.[0-9]+)*)");
    private static final Pattern REGISTRY_IDENTIFIER = Pattern.compile(
            "https?://(?:ekr\\.financnasprava\\.sk|www\\.drsr\\.sk)/.+");
    private static final String TICKED = "ticked:";
    private static final String XSLT = "http://www.w3.org/1999/XSL/Transform";
    /** Text with nothing but simple inline elements, as the layouts use in their labels. */
    private static final Pattern INLINE_MARKUP = Pattern.compile(
            "[^<{}]*(?:</?(?:b|i|u|em|strong|span|sup|sub|br)(?:\\s+(?:style|class)=\"[^\"<{}]*\")*\\s*/?>[^<{}]*)+");
    private static final Pattern ISO_DATE = Pattern.compile("(\\d{4})-(\\d{2})-(\\d{2})(?:T.*)?");
    /** Scripts and links never run or load in the preview; buttons and waiting notes only confuse. */
    private static final Set<String> REMOVED = Set.of("script", "link", "noscript", "iframe", "object", "embed",
            "button", "base", "meta");
    private static final String READING_STYLE = """
            input:disabled,select:disabled,textarea:disabled{color:#000;-webkit-text-fill-color:#000;opacity:1}
            select{-webkit-appearance:none;appearance:none;border:1px solid #c8d8b8;border-radius:3px;background:transparent;padding:1px 4px}
            textarea{resize:none}
            """;

    private FsFormPage() {
    }

    /**
     * The page, or empty when the registry has none for this form or it cannot be drawn. A form
     * of any other authority is not looked up at all.
     *
     * @param schemaIdentifier the schema's address in the request, the registry's name for a form
     */
    public static Optional<Page> render(DSSDocument document, String fsFormId, String identifier,
            String schemaIdentifier) {
        return render(document, fsFormId, identifier, schemaIdentifier, new EFormResourceLoader());
    }

    static Optional<Page> render(DSSDocument document, String fsFormId, String identifier,
            String schemaIdentifier, EFormResourceLoader loader) {
        try {
            var form = formUrl(fsFormId, identifier, schemaIdentifier, loader);
            if (form == null) {
                return Optional.empty();
            }
            var base = FsEFormResources.SOURCE_URL + form + "/";
            var path = layoutPath(loader.getResource(base + "META-INF/manifest.xml"));
            if (path == null) {
                return Optional.empty();
            }
            var layout = loader.getResource(base + path);
            if (layout == null) {
                return Optional.empty();
            }
            var data = isXDC(document.getMimeType()) ? getEformXmlFromXdcDocument(document)
                    : getXmlFromDocument(document);
            var page = draw(data, withoutDoctype(new String(layout, StandardCharsets.UTF_8)));
            if (page == null) {
                return Optional.empty();
            }
            var omitted = omitted(data, page);
            clean(page, base + "Content/", loader);
            return Optional.of(new Page(html(page), omitted));
        } catch (Exception exception) {
            // Only an extra view: the signed text is still shown.
            System.err.println("Form page unavailable: " + exception.getClass().getName());
            return Optional.empty();
        }
    }

    private static String formUrl(String fsFormId, String identifier, String schemaIdentifier,
            EFormResourceLoader loader) {
        if (fsFormId != null && !fsFormId.isBlank()) {
            return FsEFormResources.getFormUrlFromFsFormId(fsFormId, loader);
        }
        var portal = PORTAL_IDENTIFIER.matcher(identifier == null ? "" : identifier);
        if (portal.matches()) {
            return portal.group(1) + "/" + portal.group(2);
        }
        for (var candidate : new String[] { identifier, schemaIdentifier }) {
            if (candidate == null || !REGISTRY_IDENTIFIER.matcher(candidate).matches()) {
                continue;
            }
            try {
                // The site writes the folder as XSD, the registry as xsd.
                return FsEFormResources.getFormUrlFromXdcIdentifier(
                        candidate.replace("/Formulare/XSD/", "/Formulare/xsd/"), loader);
            } catch (UnknownEformException unknown) {
                // The other identifier may still name it.
            }
        }
        return null;
    }

    /**
     * Drawn straight into a tree: written out, the layouts are not well-formed XML, because they
     * put a DOCTYPE and script code into the output unescaped.
     */
    private static Document draw(Node data, String layout) throws Exception {
        var page = XMLUtils.getSecureDocumentBuilder().newDocument();
        var holder = page.createElement("page");
        page.appendChild(holder);
        XMLUtils.getSecureTransformerFactory()
                .newTransformer(new DOMSource(withMarkupAsElements(layout.replace("\r\n", "\n"))))
                .transform(new DOMSource(data), new DOMResult(holder));
        for (var child = holder.getFirstChild(); child != null; child = child.getNextSibling()) {
            if (child instanceof Element element && "html".equals(name(element))) {
                holder.removeChild(element);
                page.replaceChild(element, holder);
                return page;
            }
        }
        return null;
    }

    /**
     * The layouts write markup of their own labels as unescaped text ({@code <b>}, {@code <br/>}).
     * A tree has no unescaped text, so it becomes real elements. Only the layout's fixed texts
     * are touched, never a value of the form's data.
     */
    private static Document withMarkupAsElements(String layout) throws Exception {
        var builder = XMLUtils.getSecureDocumentBuilder();
        var stylesheet = builder.parse(new InputSource(new StringReader(layout)));
        for (var element : elements(stylesheet)) {
            if (!XSLT.equals(element.getNamespaceURI())
                    || !"yes".equals(element.getAttribute("disable-output-escaping"))) {
                continue;
            }
            element.removeAttribute("disable-output-escaping");
            var text = element.getTextContent();
            if (!"text".equals(name(element)) || !INLINE_MARKUP.matcher(text).matches()) {
                continue;
            }
            Element fragment;
            try {
                builder.setErrorHandler(null);
                fragment = builder.parse(new InputSource(new StringReader(
                        "<x xmlns=\"http://www.w3.org/1999/xhtml\">" + text + "</x>"))).getDocumentElement();
            } catch (SAXException notWellFormed) {
                continue;
            }
            for (var child = fragment.getFirstChild(); child != null; child = child.getNextSibling()) {
                var node = stylesheet.importNode(child, true);
                if (node.getNodeType() == Node.TEXT_NODE) {
                    var kept = stylesheet.createElementNS(XSLT, element.getPrefix() + ":text");
                    kept.appendChild(node);
                    node = kept;
                }
                element.getParentNode().insertBefore(node, element);
            }
            element.getParentNode().removeChild(element);
        }
        return stylesheet;
    }

    private static String layoutPath(byte[] manifest) {
        if (manifest == null) {
            return null;
        }
        var entries = getXmlFromDocument(new InMemoryDocument(manifest, "manifest.xml"))
                .getElementsByTagNameNS("urn:manifest:1.0", "file-entry");
        String found = null;
        for (int i = 0; i < entries.getLength(); i++) {
            var entry = (Element) entries.item(i);
            var path = attribute(entry, "full-path").replace('\\', '/');
            if (!"x-xslt-ro".equals(attribute(entry, "media-destination")) || !LAYOUT_PATH.matcher(path).matches()) {
                continue;
            }
            if ("sk".equalsIgnoreCase(attribute(entry, "media-language"))) {
                return path;
            }
            found = found == null ? path : found;
        }
        return found;
    }

    private static String attribute(Element element, String localName) {
        var attributes = element.getAttributes();
        for (int i = 0; i < attributes.getLength(); i++) {
            var name = attributes.item(i).getNodeName();
            if (name.equals(localName) || name.endsWith(":" + localName)) {
                return attributes.item(i).getNodeValue();
            }
        }
        return "";
    }

    static String withoutDoctype(String layout) {
        var text = layout.startsWith("\uFEFF") ? layout.substring(1) : layout;
        var matcher = NBSP_DOCTYPE.matcher(text);
        return matcher.find() ? matcher.replaceFirst("").replace("&nbsp;", "&#160;") : text;
    }

    private static void clean(Document page, String stylesBase, EFormResourceLoader loader) {
        var css = new StringBuilder();
        var removed = new ArrayList<Element>();
        for (var element : elements(page)) {
            var name = name(element);
            if ("link".equals(name) && STYLESHEET_PATH.matcher(element.getAttribute("href")).matches()) {
                var sheet = loader.getResource(stylesBase + element.getAttribute("href"));
                if (sheet != null) {
                    css.append(inlineStyle(new String(sheet, StandardCharsets.UTF_8))).append('\n');
                }
            }
            var type = element.getAttribute("type").toLowerCase(Locale.ROOT);
            if (REMOVED.contains(name)
                    || "input".equals(name) && Set.of("button", "submit", "reset", "image", "hidden").contains(type)
                    || "img".equals(name)) {
                removed.add(element);
            }
        }
        for (var element : removed) {
            // The spinner's note ("Čakajte prosím") stands beside its image.
            var parent = element.getParentNode();
            if ("img".equals(name(element)) && element.getAttribute("src").contains("loader") && parent != null
                    && parent.getParentNode() != null && !"body".equals(parent.getLocalName())) {
                parent.getParentNode().removeChild(parent);
            } else if (parent != null) {
                parent.removeChild(element);
            }
        }
        var heads = page.getElementsByTagNameNS("*", "head");
        var target = heads.getLength() > 0 ? heads.item(0) : page.getDocumentElement();
        var style = page.createElementNS(page.getDocumentElement().getNamespaceURI(), "style");
        style.setTextContent(css + READING_STYLE);
        target.appendChild(style);
    }

    /** A stylesheet that loads nothing and cannot close its own element. */
    static String inlineStyle(String css) {
        return css.replaceAll("(?i)@import[^;]*;?", "").replaceAll("(?i)url\\s*\\([^)]*\\)", "none")
                .replace("<", "");
    }

    /** HTML, not XML: an empty div written as {@code <div/>} would swallow the rest of the page. */
    private static String html(Document page) throws Exception {
        // Without the XHTML namespace the serializer knows which elements are empty.
        for (var element : elements(page)) {
            page.renameNode(element, null, name(element));
        }
        var transformer = XMLUtils.getSecureTransformerFactory().newTransformer();
        transformer.setOutputProperty(OutputKeys.METHOD, "html");
        transformer.setOutputProperty(OutputKeys.INDENT, "no");
        transformer.setOutputProperty(OutputKeys.ENCODING, "UTF-8");
        var writer = new StringWriter();
        transformer.transform(new DOMSource(page), new StreamResult(writer));
        return "<!DOCTYPE html>" + writer;
    }

    static List<String> omitted(Node data, Document page) {
        var shown = shown(page);
        var omitted = new LinkedHashSet<String>();
        collectOmitted(data, shown, omitted);
        return List.copyOf(omitted);
    }

    private static void collectOmitted(Node node, Set<String> shown, Set<String> omitted) {
        var leaf = true;
        for (var child = node.getFirstChild(); child != null; child = child.getNextSibling()) {
            if (child instanceof Element) {
                leaf = false;
                collectOmitted(child, shown, omitted);
            }
        }
        if (!(node instanceof Element element)) {
            return;
        }
        var attributes = element.getAttributes();
        for (int i = 0; i < attributes.getLength(); i++) {
            var attribute = (Attr) attributes.item(i);
            var namespaced = attribute.getName().startsWith("xmlns") || attribute.getName().contains(":");
            if (!namespaced) {
                check(attribute.getName(), attribute.getValue(), shown, omitted);
            }
        }
        if (leaf) {
            check(name(element), element.getTextContent(), shown, omitted);
        }
    }

    private static void check(String name, String raw, Set<String> shown, Set<String> omitted) {
        var value = normalized(raw);
        // An unticked box is shown by staying empty.
        if (value.isEmpty() || value.equals("0") || value.equals("false") || shown.contains(value)) {
            return;
        }
        // A one-letter code stands for a choice the page spells out ("R" for the ticked "riadny").
        if (value.length() == 1 && Character.isLetter(value.charAt(0)) && shown.stream()
                .anyMatch(text -> text.startsWith(TICKED + value.toLowerCase(Locale.ROOT)))) {
            return;
        }
        var date = ISO_DATE.matcher(value);
        if (date.matches() && shown.contains(date.group(3) + "." + date.group(2) + "." + date.group(1))) {
            return;
        }
        // Whole words only: the year of a date elsewhere does not show the year of the period.
        if (shown.stream().anyMatch(text -> (" " + text + " ").contains(" " + value + " "))) {
            return;
        }
        omitted.add(name + ": " + value);
    }

    /** What a reader sees: texts, filled fields, the chosen option and ticked boxes only. */
    private static Set<String> shown(Document page) {
        var shown = new LinkedHashSet<String>();
        for (var element : elements(page)) {
            switch (name(element)) {
                case "script", "style", "title", "noscript", "select" -> { }
                case "option" -> {
                    if (element.hasAttribute("selected")) {
                        shown.add(normalized(element.getAttribute("value")));
                        shown.add(normalized(element.getTextContent()));
                    }
                }
                case "input" -> {
                    var type = element.getAttribute("type").toLowerCase(Locale.ROOT);
                    var ticks = type.equals("radio") || type.equals("checkbox");
                    if (!type.equals("hidden") && (!ticks || element.hasAttribute("checked"))) {
                        shown.add(normalized(element.getAttribute("value")));
                        if (ticks) {
                            shown.add(TICKED + normalized(element.getAttribute("value")).toLowerCase(Locale.ROOT));
                            shown.add("1");
                            shown.add("true");
                        }
                    }
                }
                default -> {
                    for (var child = element.getFirstChild(); child != null; child = child.getNextSibling()) {
                        if (child.getNodeType() == Node.TEXT_NODE) {
                            shown.add(normalized(child.getNodeValue()));
                        }
                    }
                }
            }
        }
        shown.remove("");
        return shown;
    }

    private static String normalized(String value) {
        return value.replace('\u00A0', ' ').strip().replaceAll("\\s+", " ");
    }

    private static List<Element> elements(Document page) {
        var nodes = page.getElementsByTagNameNS("*", "*");
        var elements = new ArrayList<Element>(nodes.getLength());
        for (int i = 0; i < nodes.getLength(); i++) {
            elements.add((Element) nodes.item(i));
        }
        return elements;
    }

    private static String name(Element element) {
        return element.getLocalName() == null ? element.getNodeName() : element.getLocalName();
    }
}
