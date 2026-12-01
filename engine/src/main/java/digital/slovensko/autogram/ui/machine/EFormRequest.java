package digital.slovensko.autogram.ui.machine;

import digital.slovensko.autogram.core.eforms.dto.EFormAttributes;
import digital.slovensko.autogram.core.eforms.dto.XsltParams;

import java.nio.charset.StandardCharsets;
import java.util.Base64;

/**
 * eForm and XML Data Container attributes carried by a machine protocol sign
 * request. The field set mirrors {@code ServerSigningParameters} so the machine
 * entry point and the HTTP server entry point cannot drift apart; both end up in
 * {@code SigningParameters.buildParameters}.
 *
 * {@code schema} and {@code transformation} are base64, as on the server.
 *
 * {@code dsignerLayout} asks for the container D.Signer builds for a portal form: the data
 * object keeps its {@code .xml} name, the signature file is {@code META-INF/signatures.xml} and
 * the form's DataObjectFormat carries {@code objectDescription} and {@code objectIdentifier}
 * (the portal's objectDescription and objectFormatIdentifier, as D.Signer writes them).
 * eŽaloby (obcan.justice.sk) refused the DSS layout on sending with "Premature end of file".
 */
public record EFormRequest(
        String containerXmlns,
        String schema,
        String transformation,
        String identifier,
        String schemaIdentifier,
        String transformationIdentifier,
        String transformationLanguage,
        String transformationMediaDestinationTypeDescription,
        String transformationTargetEnvironment,
        boolean embedUsedSchemas,
        boolean autoLoadEform,
        String fsFormId,
        String packaging,
        String objectDescription,
        String objectIdentifier,
        boolean dsignerLayout) {

    public EFormRequest(String containerXmlns, String schema, String transformation, String identifier,
            String schemaIdentifier, String transformationIdentifier, String transformationLanguage,
            String transformationMediaDestinationTypeDescription, String transformationTargetEnvironment,
            boolean embedUsedSchemas, boolean autoLoadEform, String fsFormId, String packaging) {
        this(containerXmlns, schema, transformation, identifier, schemaIdentifier, transformationIdentifier,
                transformationLanguage, transformationMediaDestinationTypeDescription, transformationTargetEnvironment,
                embedUsedSchemas, autoLoadEform, fsFormId, packaging, null, null, false);
    }

    public EFormAttributes toAttributes() {
        var xsltParams = new XsltParams(
                transformationIdentifier,
                transformationLanguage,
                transformationMediaDestinationTypeDescription,
                transformationTargetEnvironment,
                null);

        return new EFormAttributes(
                identifier,
                decode(transformation),
                decode(schema),
                containerXmlns,
                schemaIdentifier,
                xsltParams,
                embedUsedSchemas);
    }

    private static String decode(String base64) {
        if (base64 == null || base64.isEmpty()) {
            return null;
        }
        try {
            return new String(Base64.getDecoder().decode(base64), StandardCharsets.UTF_8);
        } catch (IllegalArgumentException exception) {
            throw new MachineProtocolException("PROTOCOL_INVALID_REQUEST", exception);
        }
    }
}
