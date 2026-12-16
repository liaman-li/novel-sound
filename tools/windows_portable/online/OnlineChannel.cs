// No configured URLs, mutable preview tags, or loopback fallback.
using System.IO;
static class OnlineChannel
{
    internal const string Tag = "win-online-lab-49772787830";
    internal const string A = "df3bb0a3371739a02a5eae36d865372808c48109";
    internal const string B = "0712c0e5acf6ac1478aa2d91cd014a0d7d64a7ef";
    internal const string C = "99829af6371ad1875857d07703ebdefe3b0f39dc";

    internal static string Asset(Package.Offer offer, string name)
    {
        string step;
        if (offer.Current == A && offer.Target.Revision == B) step = "2";
        else if (offer.Current == B && offer.Target.Revision == C) step = "3";
        else throw new InvalidDataException("Forbidden lab transition");
        if (offer.Target.Channel != "preview" || offer.Target.Number != "1.0.207" ||
            (name != offer.Target.Archive && name != offer.Target.Archive + ".signed"))
            throw new InvalidDataException("Unexpected lab asset");
        return Tag + "/" + step + "-" + name;
    }
}
