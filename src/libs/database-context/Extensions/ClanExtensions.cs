// SPDX-License-Identifier: AGPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
// Project KONGOR V (https://github.com/guccid0nut/PKV)

namespace MERRICK.DatabaseContext.Extensions;

public static class ClanExtensions
{
    public static string GetChatChannelName(this Clan clan)
    {
        return $"Clan {clan.Name}";
    }
}
