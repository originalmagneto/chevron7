package digital.slovensko.autogram.core;

import java.io.File;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;

import digital.slovensko.autogram.core.eforms.EFormUtils;
import digital.slovensko.autogram.core.eforms.xdc.XDCBuilder;
import digital.slovensko.autogram.core.eforms.xdc.XDCValidator;
import digital.slovensko.autogram.core.errors.AutogramException;
import digital.slovensko.autogram.util.Logging;
import eu.europa.esig.dss.alert.LogOnStatusAlert;
import eu.europa.esig.dss.asic.cades.signature.ASiCWithCAdESService;
import eu.europa.esig.dss.asic.xades.signature.ASiCWithXAdESService;
import eu.europa.esig.dss.asic.xades.signature.SimpleASiCWithXAdESFilenameFactory;
import eu.europa.esig.dss.asic.xades.ASiCWithXAdESSignatureParameters;
import eu.europa.esig.dss.cades.signature.CAdESService;
import eu.europa.esig.dss.enumerations.MimeTypeEnum;
import eu.europa.esig.dss.enumerations.ObjectIdentifier;
import eu.europa.esig.dss.enumerations.ObjectIdentifierQualifier;
import eu.europa.esig.dss.enumerations.SignatureForm;
import eu.europa.esig.dss.enumerations.SignaturePackaging;
import eu.europa.esig.dss.enumerations.SignatureLevel;
import eu.europa.esig.dss.model.DSSDocument;
import eu.europa.esig.dss.model.FileDocument;
import eu.europa.esig.dss.pades.PAdESTimestampParameters;
import eu.europa.esig.dss.pades.signature.PAdESService;
import eu.europa.esig.dss.pades.timestamp.PAdESTimestampService;
import eu.europa.esig.dss.pdf.ServiceLoaderPdfObjFactory;
import eu.europa.esig.dss.spi.x509.tsp.TSPSource;
import eu.europa.esig.dss.spi.validation.CommonCertificateVerifier;
import eu.europa.esig.dss.xades.dataobject.DSSDataObjectFormat;
import eu.europa.esig.dss.xades.dataobject.DataObjectFormatBuilder;
import eu.europa.esig.dss.xades.reference.ReferenceBuilder;
import eu.europa.esig.dss.xades.reference.ReferenceIdProvider;
import eu.europa.esig.dss.xades.signature.XAdESService;

import static digital.slovensko.autogram.core.AutogramMimeType.*;
import static digital.slovensko.autogram.util.DSSUtils.getXdcfFilename;

public class SigningJob {
    private final Responder responder;
    private final DSSDocument document;
    private final SigningParameters parameters;
    private final List<DSSDocument> extraDocuments;

    private SigningJob(DSSDocument document, SigningParameters parameters, Responder responder,
            List<DSSDocument> extraDocuments) {
        this.document = document;
        this.parameters = parameters;
        this.responder = responder;
        this.extraDocuments = List.copyOf(extraDocuments);
    }

    public DSSDocument getDocument() {
        return this.document;
    }

    public SigningParameters getParameters() {
        return parameters;
    }

    public int getVisualizationWidth() {
        return parameters.getVisualizationWidth();
    }

    public void signWithKeyAndRespond(SigningKey key) throws InterruptedException, AutogramException {

        Logging.log("Signing Job: " + this.hashCode() + " file " + getDocument().getName());
        boolean isContainer = getParameters().getContainer() != null;
        var doc = switch (getParameters().getSignatureType()) {
            case XAdES -> isContainer ? signDocumentAsAsiCWithXAdeS(key) : signDocumentAsXAdeS(key);
            case CAdES -> isContainer ? signDocumentAsASiCWithCAdeS(key) : signDocumentAsCAdeS(key);
            case PAdES -> signDocumentAsPAdeS(key);
            default -> throw new RuntimeException(
                    "Unsupported signature type: " + getParameters().getSignatureType());
        };
        responder.onDocumentSigned(new SignedDocument(doc, key.getCertificate()));
    }

    public void onDocumentSignFailed(AutogramException e) {
        responder.onDocumentSignFailed(e);
    }

    private DSSDocument signDocumentAsCAdeS(SigningKey key) {
        var commonCertificateVerifier = new CommonCertificateVerifier();
        commonCertificateVerifier.setAlertOnExpiredCertificate(new LogOnStatusAlert()); // expired certificates are filtered on UI level
        var service = new CAdESService(commonCertificateVerifier);
        var jobParameters = getParameters();
        var signatureParameters = getParameters().getCAdESSignatureParameters();

        signatureParameters.setSigningCertificate(key.getCertificate());
        signatureParameters.setCertificateChain(key.getCertificateChain());

        var dataToSign = service.getDataToSign(getDocument(), signatureParameters);
        var signatureValue = key.sign(dataToSign, jobParameters.getDigestAlgorithm());

        return service.signDocument(getDocument(), signatureParameters, signatureValue);
    }

    private DSSDocument signDocumentAsAsiCWithXAdeS(SigningKey key) {
        var commonCertificateVerifier = new CommonCertificateVerifier();
        commonCertificateVerifier.setAlertOnExpiredCertificate(new LogOnStatusAlert()); // expired certificates are filtered on UI level
        var service = new ASiCWithXAdESService(commonCertificateVerifier);
        var signatureParameters = getParameters().getASiCWithXAdESSignatureParameters();

        signatureParameters.setSigningCertificate(key.getCertificate());
        signatureParameters.setCertificateChain(key.getCertificateChain());

        var documents = new ArrayList<DSSDocument>();
        documents.add(getDocument());
        documents.addAll(extraDocuments);

        var dsignerLayout = getParameters().getDSignerLayout();
        if (dsignerLayout != null)
            applyDSignerLayout(service, signatureParameters, documents, dsignerLayout);

        var contentTimestampSource = getParameters().getContentTimestampSource();
        if (contentTimestampSource != null) {
            // An AllDataObjectsTimeStamp over every data object, inside the signed properties.
            service.setTspSource(contentTimestampSource);
            signatureParameters.setContentTimestamps(List.of(service.getContentTimestamp(documents, signatureParameters)));
            // The signature never claims to precede its own content timestamp.
            signatureParameters.bLevel().setSigningDate(new Date());
        }

        if (signatureParameters.getSignatureLevel().equals(SignatureLevel.XAdES_BASELINE_T))
            service.setTspSource(getParameters().getTspSource());

        if (extraDocuments.isEmpty()) {
            var dataToSign = service.getDataToSign(getDocument(), signatureParameters);
            var signatureValue = key.sign(dataToSign, getParameters().getDigestAlgorithm());
            return service.signDocument(getDocument(), signatureParameters, signatureValue);
        }
        var dataToSign = service.getDataToSign(documents, signatureParameters);
        var signatureValue = key.sign(dataToSign, getParameters().getDigestAlgorithm());
        return service.signDocument(documents, signatureParameters, signatureValue);
    }

    /// D.Signer's container for a portal form (eŽaloby): `META-INF/signatures.xml`, and the form's
    /// DataObjectFormat with the form's name and schema as D.Signer writes them. DSS names the
    /// references only while it builds them, so they are built here first with its own builder
    /// and ids, and the DataObjectFormat list (which then replaces the default one) points at them.
    private static void applyDSignerLayout(ASiCWithXAdESService service, ASiCWithXAdESSignatureParameters parameters,
            List<DSSDocument> documents, SigningParameters.DSignerLayout layout) {
        var filenames = new SimpleASiCWithXAdESFilenameFactory();
        filenames.setSignatureFilename("META-INF/signatures.xml");
        service.setAsicFilenameFactory(filenames);

        // ASiC-E signs its data objects detached; DSS sets this itself only once it signs.
        parameters.setSignaturePackaging(SignaturePackaging.DETACHED);
        var idProvider = new ReferenceIdProvider();
        idProvider.setSignatureParameters(parameters);
        var references = new ReferenceBuilder(documents, parameters, idProvider).build();
        parameters.setReferences(references);

        var formats = new DataObjectFormatBuilder().setReferences(references).build();
        if (!formats.isEmpty()) {
            DSSDataObjectFormat form = formats.get(0);
            form.setDescription(layout.description());
            if (layout.identifier() != null)
                form.setObjectIdentifier(new UriObjectIdentifier(layout.identifier()));
        }
        parameters.setDataObjectFormatList(formats);
    }

    /// An ObjectIdentifier given only by a URI, written as D.Signer writes the form.xsd URI:
    /// `<xades:Identifier>` with no Qualifier.
    private record UriObjectIdentifier(String uri) implements ObjectIdentifier {
        @Override
        public String getUri() {
            return uri;
        }

        @Override
        public String getOid() {
            return null;
        }

        @Override
        public String getDescription() {
            return null;
        }

        @Override
        public String[] getDocumentationReferences() {
            return null;
        }

        @Override
        public ObjectIdentifierQualifier getQualifier() {
            return null;
        }
    }

    private DSSDocument signDocumentAsXAdeS(SigningKey key) {
        var commonCertificateVerifier = new CommonCertificateVerifier();
        commonCertificateVerifier.setAlertOnExpiredCertificate(new LogOnStatusAlert()); // expired certificates are filtered on UI level
        var service = new XAdESService(commonCertificateVerifier);
        var jobParameters = getParameters();
        var signatureParameters = getParameters().getXAdESSignatureParameters();

        signatureParameters.setSigningCertificate(key.getCertificate());
        signatureParameters.setCertificateChain(key.getCertificateChain());

        var dataToSign = service.getDataToSign(getDocument(), signatureParameters);
        var signatureValue = key.sign(dataToSign, jobParameters.getDigestAlgorithm());

        return service.signDocument(getDocument(), signatureParameters, signatureValue);
    }

    private DSSDocument signDocumentAsASiCWithCAdeS(SigningKey key) {
        var commonCertificateVerifier = new CommonCertificateVerifier();
        commonCertificateVerifier.setAlertOnExpiredCertificate(new LogOnStatusAlert()); // expired certificates are filtered on UI level
        var service = new ASiCWithCAdESService(commonCertificateVerifier);
        var jobParameters = getParameters();
        var signatureParameters = getParameters().getASiCWithCAdESSignatureParameters();

        signatureParameters.setSigningCertificate(key.getCertificate());
        signatureParameters.setCertificateChain(key.getCertificateChain());

        if (signatureParameters.getSignatureLevel().equals(SignatureLevel.CAdES_BASELINE_T))
            service.setTspSource(getParameters().getTspSource());

        var dataToSign = service.getDataToSign(getDocument(), signatureParameters);
        var signatureValue = key.sign(dataToSign, jobParameters.getDigestAlgorithm());

        return service.signDocument(getDocument(), signatureParameters, signatureValue);
    }

    private DSSDocument signDocumentAsPAdeS(SigningKey key) {
        var commonCertificateVerifier = new CommonCertificateVerifier();
        commonCertificateVerifier.setAlertOnExpiredCertificate(new LogOnStatusAlert()); // expired certificates are filtered on UI level
        var service = new PAdESService(commonCertificateVerifier);
        var jobParameters = getParameters();
        var signatureParameters = getParameters().getPAdESSignatureParameters();

        signatureParameters.setSigningCertificate(key.getCertificate());
        signatureParameters.setCertificateChain(key.getCertificateChain());

        var document = getDocument();
        var contentTimestampSource = jobParameters.getContentTimestampSource();
        if (contentTimestampSource != null) {
            // A document timestamp revision the signature then covers: the PAdES way of
            // including a qualified timestamp in the signed data (MIRRI, § 23 ods. 1 písm. b)).
            // PAdESTimestampService directly, not PAdESService.timestamp: that one first adds
            // validation data for a signature already at Baseline T, which needs revocation data
            // this verifier cannot fetch, and refused the second signature of a signed PDF (F12).
            var timestampParameters = new PAdESTimestampParameters();
            timestampParameters.setDigestAlgorithm(jobParameters.getDigestAlgorithm());
            document = new PAdESTimestampService(contentTimestampSource,
                    new ServiceLoaderPdfObjFactory().newSignatureTimestampService())
                    .timestampDocument(document, timestampParameters);
            if (signatureParameters.getImageParameters().isEmpty())
                signatureParameters.bLevel().setSigningDate(new Date());
        }

        if (signatureParameters.getSignatureLevel().equals(SignatureLevel.PAdES_BASELINE_T)) {
            service.setTspSource(getParameters().getTspSource());
            signatureParameters.setContentSize(9472*2);
        }

        var dataToSign = service.getDataToSign(document, signatureParameters);
        var signatureValue = key.sign(dataToSign, jobParameters.getDigestAlgorithm());

        return service.signDocument(document, signatureParameters, signatureValue);
    }

    public static FileDocument createDSSFileDocumentFromFile(File file) {
        var fileDocument = new FileDocument(file);

        if (fileDocument.getName().endsWith(".xdcf"))
            fileDocument.setMimeType(XML_DATACONTAINER_WITH_CHARSET);

        else if (isXDC(fileDocument.getMimeType()) || isXML(fileDocument.getMimeType()) && XDCValidator.isXDCContent(fileDocument))
            fileDocument.setMimeType(AutogramMimeType.XML_DATACONTAINER_WITH_CHARSET);

        else if (isTxt(fileDocument.getMimeType()))
            fileDocument.setMimeType(AutogramMimeType.TEXT_WITH_CHARSET);

        return fileDocument;
    }

    private static SigningJob build(DSSDocument document, SigningParameters params, Responder responder,
            List<DSSDocument> extraDocuments) {
        if (params.shouldCreateXdc() && !isXDC(document.getMimeType()) && !isAsice(document.getMimeType()))
            document = XDCBuilder.transform(params, document.getName(), EFormUtils.getXmlFromDocument(document));

        if (isTxt(document.getMimeType()))
            document.setMimeType(AutogramMimeType.TEXT_WITH_CHARSET);

        if (isXDC(document.getMimeType())) {
            // A record signed alone keeps the bare MIME EZZK accepted; eForm XDCs keep the charset form.
            document.setMimeType(params.isPlainRecordXdc()
                    ? AutogramMimeType.XML_DATACONTAINER
                    : AutogramMimeType.XML_DATACONTAINER_WITH_CHARSET);
            // D.Signer keeps a portal form's ".xml" name, and eŽaloby looks for it.
            document.setName(params.getDSignerLayout() != null
                    ? dsignerFilename(document.getName())
                    : getXdcfFilename(document.getName()));
        }

        // Acrobat hides a PAdES signature whose revision still asks it to redraw the form
        // fields. Only PAdES: an ASiC-E data object stays the source itself. An appended clause
        // is signed exactly as veraPDF checked it.
        if (params.getSignatureType() == SignatureForm.PAdES && isPDF(document.getMimeType())
                && !params.appendsClause())
            document = PdfFormAppearances.withGeneratedAppearances(document);

        return new SigningJob(document, params, responder, extraDocuments);
    }

    static String dsignerFilename(String name) {
        var base = name == null ? "document" : name.replaceFirst("(?i)(\\.xml)?\\.xdcf$", "").replaceFirst("(?i)\\.xml$", "");
        return base + ".xml";
    }

    public static SigningJob buildFromRequest(DSSDocument document, SigningParameters params, Responder responder) {
        return build(document, params, responder, List.of());
    }

    public static SigningJob buildFromRequest(DSSDocument document, SigningParameters params, Responder responder,
            List<DSSDocument> extraDocuments) {
        return build(document, params, responder, extraDocuments);
    }

    public static SigningJob buildFromFile(File file, Responder responder, boolean checkPDFACompliance, SignatureLevel signatureType, boolean isEn319132, TSPSource tspSource, boolean plainXmlEnabled) {
        var document = createDSSFileDocumentFromFile(file);
        var parameters = getParametersForFile(document, checkPDFACompliance, signatureType, isEn319132, tspSource, plainXmlEnabled);
        return build(document, parameters, responder, List.of());
    }

    private static SigningParameters getParametersForFile(FileDocument document, boolean checkPDFACompliance, SignatureLevel signatureType, boolean isEn319132, TSPSource tspSource, boolean plainXmlEnabled) {
        var level = SignatureValidator.getSignedDocumentSignatureLevel(SignatureValidator.getSignedDocumentSimpleReport(document));
        if (level != null) switch (level.getSignatureForm()) {
            case PAdES:
                return SigningParameters.buildForPDF(document, checkPDFACompliance, isEn319132, tspSource);
            case XAdES:
                return SigningParameters.buildForASiCWithXAdES(document, checkPDFACompliance, isEn319132, tspSource, plainXmlEnabled);
            case CAdES:
                return SigningParameters.buildForASiCWithCAdES(document, checkPDFACompliance, isEn319132, tspSource, plainXmlEnabled);
            default:
                ;
        }

        if (isPDF(document.getMimeType())) switch (signatureType) {
            case PAdES_BASELINE_B:
            case PAdES_BASELINE_T:
                return SigningParameters.buildForPDF(document, checkPDFACompliance, isEn319132, tspSource);
            case XAdES_BASELINE_B:
                return SigningParameters.buildForASiCWithXAdES(document, checkPDFACompliance, isEn319132, tspSource, plainXmlEnabled);
            case CAdES_BASELINE_B:
                return SigningParameters.buildForASiCWithCAdES(document, checkPDFACompliance, isEn319132, tspSource, plainXmlEnabled);
            default:
                ;
        }

        return SigningParameters.buildForASiCWithXAdES(document, checkPDFACompliance, isEn319132, tspSource, plainXmlEnabled);
    }

    public boolean shouldCheckPDFCompliance() {
        return parameters.getCheckPDFACompliance() && isPDF(document.getMimeType());
    }
}
