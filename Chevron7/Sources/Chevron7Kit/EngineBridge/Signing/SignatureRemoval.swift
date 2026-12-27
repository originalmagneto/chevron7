// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

/// Every place that removes a signature says the same.
public enum SignatureRemoval {
    public static let title = "Odstrániť vizuálny podpis?"

    public static func message(syncsWithPhone: Bool) -> String {
        syncsWithPhone
            ? "Obrázok sa odstráni aj z iPhonu a iPadu, kde sa nedá obnoviť. Na tomto Macu ho nájdete medzi odstránenými a môžete ho znova pridať. Podpísané dokumenty sa nezmenia."
            : "Obrázok sa presunie medzi odstránené, kde ho nájdete vo Finderi. Podpísané dokumenty sa nezmenia."
    }
}
