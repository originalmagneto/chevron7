package digital.slovensko.autogram.core;

import com.google.gson.JsonObject;
import org.apache.pdfbox.Loader;
import org.apache.pdfbox.cos.COSName;

import java.io.File;
import java.nio.file.Files;

/** Local PDF/A preflight and loss-averse conversion. Only writes to private staging. */
public final class AssistantPdfa {
    private AssistantPdfa() {}

    static JsonObject inspect(File file) throws Exception {
        var facts = PdfConversionFacts.read(Files.readAllBytes(file.toPath()));
        facts.remove("embeddedFileNames");
        facts.remove("pdfaErrors");
        try (var pdf = Loader.loadPDF(file)) {
            var catalog = pdf.getDocumentCatalog();
            boolean signed = !pdf.getSignatureDictionaries().isEmpty();
            boolean form = catalog.getAcroForm(null) != null;
            boolean attachment = facts.get("hasEmbeddedFiles").getAsBoolean()
                || catalog.getCOSObject().containsKey(COSName.getPDFName("AF"));
            for (var page : pdf.getPages()) {
                attachment |= page.getCOSObject().containsKey(COSName.getPDFName("AF"));
                for (var annotation : page.getAnnotations()) {
                    form |= "Widget".equals(annotation.getSubtype());
                }
            }
            facts.addProperty("signed", signed);
            facts.addProperty("form", form);
            facts.addProperty("hasEmbeddedFiles", attachment);
            facts.addProperty("encrypted", pdf.isEncrypted());
            facts.addProperty("matches2b", facts.get("pdfaCompliant").getAsBoolean()
                && facts.has("declaredPdfaPart") && facts.get("declaredPdfaPart").getAsInt() == 2
                && facts.has("declaredPdfaConformance") && "B".equals(facts.get("declaredPdfaConformance").getAsString()));
            facts.addProperty("canRewrite", !pdf.isEncrypted() && !signed && !form && !attachment
                && pdf.getNumberOfPages() > 0 && !catalog.getCOSObject().containsKey(COSName.PERMS));
            return facts;
        }
    }

    public static void main(String[] args) {
        try {
            var input = new File(args[0]);
            var facts = inspect(input);
            if (args.length == 3) {
                var out = new File(args[1]);
                if (facts.get("matches2b").getAsBoolean()) {
                    Files.copy(input.toPath(), out.toPath());
                    facts.addProperty("unchanged", true);
                } else {
                    if (!facts.get("canRewrite").getAsBoolean()) System.exit(4);
                    PdfaNormalize.normalize(input, out, new File(args[2]), "Dokument");
                    var output = inspect(out);
                    if (!output.get("matches2b").getAsBoolean()
                            || !facts.get("pages").equals(output.get("pages"))) System.exit(3);
                    facts = output;
                    facts.addProperty("unchanged", false);
                }
            }
            System.out.println(facts);
        } catch (Exception error) {
            System.exit(2);
        }
    }
}
