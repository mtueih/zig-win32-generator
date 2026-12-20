// SPDX-License-Identifier: ISC
using System.Globalization;

namespace WinmdExporter;

/// <summary>
/// The one rule set for CLI assembly identity comparison, used by every identity comparison in
/// the exporter (enum-identity resolution and TypeRef scope lookup).
///
/// - Simple name: <see cref="StringComparison.Ordinal"/>. Metadata simple names are case-sensitive.
/// - Culture: <c>null</c>/empty both mean "neutral"; otherwise <see cref="StringComparison.OrdinalIgnoreCase"/>
///   (culture names are case-insensitive), so <c>null</c> and <c>""</c> are equal.
/// - Public key token: <see cref="StringComparison.OrdinalIgnoreCase"/> (it is hexadecimal), and
///   <c>null</c> and <c>""</c> (unsigned) are equal.
/// - Version: normalized to the 4-part numeric form "M.m.r.b". An absent <c>null</c>/<see cref="Version"/>
///   is the unspecified version "0.0.0.0", so it compares equal to an explicit 0.0.0.0.
///
/// <see cref="Matches"/> takes each requested component as "must match" when non-null and "any" when
/// null; an empty string is a concrete value (the neutral culture / unsigned token).
/// </summary>
internal static class AssemblyIdentityMatcher
{
    /// <summary>The version used whenever no version is specified in metadata or by a request.</summary>
    public const string UnspecifiedVersion = "0.0.0.0";

    /// <summary>
    /// Formats a metadata version, mapping an absent version to the unspecified "0.0.0.0".
    /// </summary>
    public static string NormalizeVersion(Version? version) =>
        version is null ? UnspecifiedVersion :
        $"{version.Major.ToString(CultureInfo.InvariantCulture)}.{version.Minor.ToString(CultureInfo.InvariantCulture)}.{version.Build.ToString(CultureInfo.InvariantCulture)}.{version.Revision.ToString(CultureInfo.InvariantCulture)}";

    /// <summary>
    /// Parses version text into the 4-part numeric form. A missing/empty text is the unspecified
    /// "0.0.0.0"; a one- to four-part numeric text ("1.2", "1.2.3", "1.2.3.4") is expanded with
    /// zeros; anything else (including a five-part "1.2.3.4.5") yields <c>null</c> instead of throwing.
    /// </summary>
    public static string? NormalizeVersionText(string? text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return UnspecifiedVersion;
        }
        string[] parts = text.Split('.');
        if (parts.Length is < 1 or > 4)
        {
            return null;
        }
        var numbers = new ushort[4];
        for (int i = 0; i < parts.Length; i++)
        {
            if (!ushort.TryParse(parts[i], NumberStyles.None, CultureInfo.InvariantCulture, out ushort n))
            {
                return null;
            }
            numbers[i] = n;
        }
        return $"{numbers[0].ToString(CultureInfo.InvariantCulture)}.{numbers[1].ToString(CultureInfo.InvariantCulture)}.{numbers[2].ToString(CultureInfo.InvariantCulture)}.{numbers[3].ToString(CultureInfo.InvariantCulture)}";
    }

    /// <summary>Simple names are case-sensitive; two absent names match.</summary>
    public static bool NameMatches(string? a, string? b) =>
        string.Equals(a ?? "", b ?? "", StringComparison.Ordinal);

    /// <summary>Culture is case-insensitive and <c>null</c>/empty both mean neutral.</summary>
    public static bool CultureMatches(string? a, string? b) =>
        string.Equals(NormalizeCulture(a), NormalizeCulture(b), StringComparison.OrdinalIgnoreCase);

    /// <summary>The public key token is hexadecimal (case-insensitive); <c>null</c>/empty (unsigned) both mean none.</summary>
    public static bool PublicKeyTokenMatches(string? a, string? b) =>
        string.Equals(a ?? "", b ?? "", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// Versions compare by their 4-part normalized form; two absent versions both mean "0.0.0.0".
    /// </summary>
    public static bool VersionMatches(Version? actual, Version? requested) =>
        string.Equals(NormalizeVersion(actual), NormalizeVersion(requested), StringComparison.Ordinal);

    /// <summary>
    /// Compares two version texts by their 4-part normalized form; garbage input yields <c>false</c>
    /// (it can never equal another version, including an unspecified one).
    /// </summary>
    public static bool VersionMatchesText(string? actual, string? requested) =>
        string.Equals(NormalizeVersionText(actual), NormalizeVersionText(requested), StringComparison.Ordinal);

    /// <summary>
    /// Compares an actual metadata identity against a requested identity. A null requested component
    /// means "any version/culture/token"; an empty string is the concrete neutral culture or the
    /// unsigned token.
    /// </summary>
    public static bool Matches(AssemblyIdentity actual, string requestedName, string? requestedVersion, string? requestedCulture, string? requestedPublicKeyToken)
    {
        if (!NameMatches(actual.Name, requestedName))
        {
            return false;
        }
        if (requestedVersion is not null &&
            !VersionMatchesText(actual.Version, requestedVersion))
        {
            return false;
        }
        if (requestedCulture is not null && !CultureMatches(actual.Culture, requestedCulture))
        {
            return false;
        }
        if (requestedPublicKeyToken is not null && !PublicKeyTokenMatches(actual.PublicKeyToken, requestedPublicKeyToken))
        {
            return false;
        }
        return true;
    }

    private static string NormalizeCulture(string? culture) => culture ?? "";
}
