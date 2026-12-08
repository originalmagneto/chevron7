package digital.slovensko.autogram.core.eforms;

import digital.slovensko.autogram.core.eforms.dto.ManifestXsltEntry;
import digital.slovensko.autogram.util.XMLUtils;
import eu.europa.esig.dss.model.DSSDocument;
import eu.europa.esig.dss.model.InMemoryDocument;
import eu.europa.esig.dss.service.http.commons.FileCacheDataLoader;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Assertions;
import org.w3c.dom.NodeList;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;

public class EFormResourceLoaderTest {
	private static final String SOURCE_URL = "https://test.example/";
	private static final String FORM_URL = "form";
	private static final String RESOURCE_PATH = SOURCE_URL + FORM_URL + "/Content/";

	@Test
	void getManifestXsltEntriesParsesXsltWhenDestinationTypeDescriptionIsEmpty() throws Exception {
		var htmlXsltUrl = RESOURCE_PATH + "form.UDZSRozhodnutie.html.xslt";
		var signingXsltUrl = RESOURCE_PATH + "form.UDZSRozhodnutie.sb.xslt";
		var dataLoader = new TestDataLoader(Map.of(
				htmlXsltUrl, "PovolenieZdravotnictvo.html.xslt",
				signingXsltUrl, "PovolenieZdravotnictvo.sb.xslt"));
		var resourceLoader = new EFormResourceLoader(dataLoader);

		var entries = resourceLoader.getManifestXsltEntries(
				getManifestFileEntries("manifest_media_destination_type_description_empty.xml"), SOURCE_URL, FORM_URL);

		Assertions.assertEquals(List.of("HTML", "HTML"), entries.stream()
				.map(entry -> entry.destinationType())
				.toList());
		Assertions.assertEquals(List.of(htmlXsltUrl, signingXsltUrl), dataLoader.getRequestedUrls());
	}

	@Test
	void getManifestXsltEntriesUsesDeclaredDestinationTypeDescription() throws Exception {
		var dataLoader = new TestDataLoader(Map.of());
		var resourceLoader = new EFormResourceLoader(dataLoader);

		var entries = resourceLoader.getManifestXsltEntries(
				getManifestFileEntries("manifest_media_destination_type_description_ok.xml"), SOURCE_URL, FORM_URL);

		Assertions.assertEquals(List.of("HTML", "HTML"), entries.stream()
				.map(entry -> entry.destinationType())
				.toList());
		Assertions.assertTrue(dataLoader.getRequestedUrls().isEmpty());
	}

	@Test
	void blockedDownloadWithoutTransportCauseRemainsAMissingResource() {
		var loader = new EFormResourceLoader(new InlineDataLoader(Map.of()));
		Assertions.assertNull(Assertions.assertDoesNotThrow(() -> loader.getResource("https://test.example/missing")));
	}

	@Test
	void selectXsltDoesNotThrowWhenEntryLanguageIsNull() {
		var entries = new ArrayList<ManifestXsltEntry>();
		entries.add(new ManifestXsltEntry(null, null, "HTML", null, "x.xslt", "sign"));

		var result = Assertions.assertDoesNotThrow(
				() -> new EFormResourceLoader(new TestDataLoader(Map.of())).selectXslt(entries, null, "sk", null, null, null, "prefix/"));

		Assertions.assertNull(result);
	}

	@Test
	void selectXsltMatchesLanguageIgnoringCase() {
		var entries = new ArrayList<ManifestXsltEntry>();
		entries.add(new ManifestXsltEntry("application/xslt+xml", "sk", "HTML", null, "form.sb.xslt", "sign"));

		var result = new EFormResourceLoader(new TestDataLoader(Map.of())).selectXslt(entries, null, "SK", null, null, null, "prefix/");

		Assertions.assertEquals("form.sb.xslt", result.fullPath());
	}

	@Test
	void selectXsltKeepsEntryWithRequestedTargetEnvironment() {
		var entries = new ArrayList<ManifestXsltEntry>();
		entries.add(new ManifestXsltEntry("application/xslt+xml", "sk", "HTML", "A", "form.sb.xslt", "sign"));
		entries.add(new ManifestXsltEntry("application/xslt+xml", "sk", "HTML", "B", "form2.sb.xslt", "sign"));

		var result = new EFormResourceLoader(new TestDataLoader(Map.of())).selectXslt(entries, null, null, "B", null, null, "prefix/");

		Assertions.assertEquals("form2.sb.xslt", result.fullPath());
	}

	@Test
	void selectXsltTreatsTargetEnvironmentAsPreferenceOnly() {
		var entries = new ArrayList<ManifestXsltEntry>();
		entries.add(new ManifestXsltEntry("application/xslt+xml", "sk", "HTML", null, "form.sb.xslt", "sign"));

		var result = new EFormResourceLoader(new TestDataLoader(Map.of())).selectXslt(entries, null, null, "Web", null, null, "prefix/");

		Assertions.assertEquals("form.sb.xslt", result.fullPath());
	}

	@Test
	void selectXsltPrefersTheDigestOverOtherPreferences() throws Exception {
		var viewXslt = "<xsl:stylesheet version=\"1.0\" xmlns:xsl=\"http://www.w3.org/1999/XSL/Transform\"><xsl:output method=\"html\"/></xsl:stylesheet>";
		var signXslt = "<xsl:stylesheet version=\"1.0\" xmlns:xsl=\"http://www.w3.org/1999/XSL/Transform\"><xsl:output method=\"text\"/></xsl:stylesheet>";
		var dataLoader = new InlineDataLoader(Map.of("prefix/form.html.xslt", viewXslt, "prefix/form.sb.xslt", signXslt));
		var canonicalization = "http://www.w3.org/2006/12/xml-c14n11";
		var digest = EFormUtils.computeDigest(viewXslt.getBytes(java.nio.charset.StandardCharsets.UTF_8), canonicalization,
				eu.europa.esig.dss.enumerations.DigestAlgorithm.SHA256, EFormUtils.ENCODING);
		var entries = new ArrayList<ManifestXsltEntry>();
		entries.add(new ManifestXsltEntry("application/xslt+xml", "sk", "HTML", null, "form.sb.xslt", "sign"));
		entries.add(new ManifestXsltEntry("application/xslt+xml", "sk", "HTML", null, "form.html.xslt", "view"));

		var result = new EFormResourceLoader(dataLoader).selectXslt(entries, null, null, null, digest, canonicalization, "prefix/");

		Assertions.assertEquals("form.html.xslt", result.fullPath());
	}

	private static final class InlineDataLoader extends FileCacheDataLoader {
		private final Map<String, String> contentByUrl;

		private InlineDataLoader(Map<String, String> contentByUrl) {
			this.contentByUrl = contentByUrl;
		}

		@Override
		public DSSDocument getDocument(String url) {
			var content = contentByUrl.get(url);
			if (content == null)
				throw new eu.europa.esig.dss.spi.exception.DSSExternalResourceException("HTTP status code : 404");
			return new InMemoryDocument(content.getBytes(java.nio.charset.StandardCharsets.UTF_8), url);
		}
	}

	private static NodeList getManifestFileEntries(String filename) throws Exception {
		try (var input = EFormResourceLoaderTest.class.getResourceAsStream(
				"/digital/slovensko/autogram/crystal_test_data/" + filename)) {
			var document = XMLUtils.getSecureDocumentBuilder().parse(Objects.requireNonNull(input));
			return document.getElementsByTagNameNS("urn:manifest:1.0", "file-entry");
		}
	}

	private static final class TestDataLoader extends FileCacheDataLoader {
		private final Map<String, String> fixturesByUrl;
		private final List<String> requestedUrls = new ArrayList<>();

		private TestDataLoader(Map<String, String> fixturesByUrl) {
			this.fixturesByUrl = fixturesByUrl;
		}

		@Override
		public DSSDocument getDocument(String url) {
			requestedUrls.add(url);

			var fixture = fixturesByUrl.get(url);
			if (fixture == null)
				return null;

			try (var input = EFormResourceLoaderTest.class.getResourceAsStream(
					"/digital/slovensko/autogram/crystal_test_data/" + fixture)) {
				return new InMemoryDocument(Objects.requireNonNull(input).readAllBytes(), fixture);
			} catch (IOException e) {
				throw new UncheckedIOException(e);
			}
		}

		private List<String> getRequestedUrls() {
			return requestedUrls;
		}
	}
}