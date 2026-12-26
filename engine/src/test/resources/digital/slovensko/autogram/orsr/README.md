# ORSR signing fixtures

The raw XML signing tests resolve both Ministry URLs through the actual form loader. A test-scoped cache supplies the matching public XSD and XSLT without sending a network request. The schema validator, container builder and test signer run normally. These resources live only on the test classpath.

The [Ministry of Justice catalogue](https://www.justice.gov.sk/dokumenty/2024/05/Zoznam-publikovanych-a-verejne-dostupnych-XSD-schem-a-prezentacnych-transformacii.pdf) lists the August 2023 schemas and presentation templates. The archives below preserve the published files. The gzip streams use `gzip -n -9`. Each digest covers the decompressed bytes, including any BOM and original line endings.

| Original resource | Public snapshot | SHA-256 |
| --- | --- | --- |
| FUPA.2023.08.21.xsd | [21 April 2025](https://web.archive.org/web/20250421114943id_/http://eformulare.justice.sk/schemasAndTransformations/FUPA.2023.08.21.xsd) | `ac08209992149ad8dcd07a09c9005ab087e915b695c2a76e41fbbfd1c792772b` |
| FUPA.2023.08.21.xslt | [21 April 2025](https://web.archive.org/web/20250421115802id_/http://eformulare.justice.sk/schemasAndTransformations/FUPA.2023.08.21.xslt) | `8afd3495c3ca846f5e374cf074b0032b138eedae4862bf433264a0683f43de55` |
| FUZS.2023.08.21.xsd | [21 April 2025](https://web.archive.org/web/20250421140438id_/http://eformulare.justice.sk/schemasAndTransformations/FUZS.2023.08.21.xsd) | `cb689d53d039c8e28534892481a33365b48936e94c041535e2ad940c745f81cb` |
| FUZS.2023.08.21.xslt | [21 April 2025](https://web.archive.org/web/20250421143535id_/http://eformulare.justice.sk/schemasAndTransformations/FUZS.2023.08.21.xslt) | `deba80bb3e9e434b5760f99df2d7b2d14417c38b522c7f33ee617ff10ad208f8` |

- **FUPS** uses the June 2023 schema and presentation embedded in the existing `../FUPS.xdc.xml`. A changed root element must fail schema validation.
- **FUZS** uses the original `../fuzs_new.xml`. Its stylesheet instruction supplies the form location.
- **FUPA** uses a second blank form derived from `../FUPA.xml`. Its namespace, schema location and stylesheet identify August 2023. That version replaces the old `SplynutiePO` block with the required `PremenaPO`, `RozdelovanaPO`, `OstatneNastupnickePO` and `CezhranicnaZmenaPravnejFormyPO` blocks. Each includes the legal-form code and the domestic or foreign classification as child elements. The June resources were unavailable. The original XML stays intact, and a separate test requires an explicit failure when its own schema is missing.

To check the live service for all three original raw documents, run the following from the engine directory with a JavaFX JDK 25. This check depends on the Ministry host and can time out independently of fixture validation.

```sh
AUTOGRAM_REQUIRE_QPDF=1 ./mvnw -B -Psystem-jdk,smoke '-Dtest=AutogramTests#testSignOrsrWithLiveMinistryResources' test
```
