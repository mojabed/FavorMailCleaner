-- FavorMailCleaner.lua
-- Auto deletes favor completion system mails when the mailbox is opened.

-- Slash commands: /fmc on | off | toggle

local FavorMailCleaner = {
    enabled           = true,
    isScanning        = false,
    currentWorkingMail = nil,
    pendingDelete     = {},
    antiKick          = 0,
    mailRetryCount    = 0,   -- retries for the current mail in ProcessNextMail
}
local ANTI_KICK_MAX = 40
local MAIL_RETRY_MAX = 8     -- max retries per mail before skipping

local FAVOR_NPCS = {
    "Lady Arabelle Davaux",
    "Holgunn One-Eye",
    "Battlereeve Urcelmo",
}

local function GetLatencyDelay()
    return math.max(GetLatency() + 10, 300)
end

local function IsFavorMail(senderDisplayName, subject, fromSystem)
    if not fromSystem then return false end
    if not senderDisplayName or not subject then return false end
    local senderLower = string.lower(senderDisplayName)
    local subjectLower = string.lower(subject)
    for _, npcName in ipairs(FAVOR_NPCS) do
        local expectedSubject = "a favor for " .. string.lower(npcName)
        if senderLower == string.lower(npcName) and subjectLower == expectedSubject then
            return true
        end
    end
    return false
end

local function ProcessNextMail()
    if #FavorMailCleaner.pendingDelete == 0 then
        d("[FavorMailCleaner] All favor mails processed.")
        FavorMailCleaner.isScanning = false
        EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_READABLE)
        EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_REMOVED)
        return
    end

    if FavorMailCleaner.antiKick > ANTI_KICK_MAX then
        FavorMailCleaner.antiKick = 0
        FavorMailCleaner.isScanning = false
        return
    end

    local mailId = FavorMailCleaner.pendingDelete[1]
    FavorMailCleaner.currentWorkingMail = mailId

    local readOk, isReady = pcall(IsReadMailInfoReady, mailId)
    if readOk and isReady then
        FavorMailCleaner.antiKick = FavorMailCleaner.antiKick + 1
        FavorMailCleaner.mailRetryCount = 0
        d("[FavorMailCleaner] Mail already readable — deleting.")
        pcall(DeleteMail, mailId)
        return
    end

    FavorMailCleaner.mailRetryCount = (FavorMailCleaner.mailRetryCount or 0) + 1
    if FavorMailCleaner.mailRetryCount > MAIL_RETRY_MAX then
        d("[FavorMailCleaner] Skipping stuck mail after retries.")
        table.remove(FavorMailCleaner.pendingDelete, 1)
        FavorMailCleaner.mailRetryCount = 0
        zo_callLater(ProcessNextMail, GetLatencyDelay())
        return
    end

    pcall(RequestReadMail, mailId)

    zo_callLater(function()
        if FavorMailCleaner.currentWorkingMail == mailId
                and #FavorMailCleaner.pendingDelete > 0
                and AreId64sEqual(FavorMailCleaner.pendingDelete[1], mailId) then
            ProcessNextMail()
        end
    end, GetLatencyDelay())
end

local function FindFavorMails()
    if not FavorMailCleaner.enabled then return end

    FavorMailCleaner.pendingDelete = {}
    FavorMailCleaner.antiKick = 0
    FavorMailCleaner.mailRetryCount = 0

    local nextMail = GetNextMailId(nil)
    if not nextMail then
        FavorMailCleaner.isScanning = false
        EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_READABLE)
        EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_REMOVED)
        return
    end

    while nextMail do
        local ok, senderDisplayName, _, subject, _, _, fromSystem, fromCS =
            pcall(GetMailItemInfo, nextMail)

        if ok and IsFavorMail(senderDisplayName, subject, fromSystem) then
            table.insert(FavorMailCleaner.pendingDelete, nextMail)
        end
        nextMail = GetNextMailId(nextMail)
    end

    if #FavorMailCleaner.pendingDelete > 0 then
        d(string.format("[FavorMailCleaner] %d favor mails found.", #FavorMailCleaner.pendingDelete))
        zo_callLater(ProcessNextMail, GetLatencyDelay())
    else
        d("[FavorMailCleaner] No favor mails found.")
        FavorMailCleaner.isScanning = false
        EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_READABLE)
        EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_REMOVED)
    end
end

local function OnMailReadable(_, mailId)
    local pending = FavorMailCleaner.pendingDelete
    if not pending or #pending == 0 then return end

    if AreId64sEqual(pending[1], mailId) then
        FavorMailCleaner.antiKick = FavorMailCleaner.antiKick + 1
        FavorMailCleaner.mailRetryCount = 0
        d("[FavorMailCleaner] Mail readable — deleting.")
        -- Defer DeleteMail to next frame to avoid race condition
        zo_callLater(function() pcall(DeleteMail, mailId) end, 1)
    end
end

local function OnMailRemoved(_, mailId)
    local pending = FavorMailCleaner.pendingDelete
    if not pending or #pending == 0 then return end

    if AreId64sEqual(pending[1], mailId) then
        table.remove(pending, 1)
        FavorMailCleaner.mailRetryCount = 0
        if #pending > 0 then
            zo_callLater(ProcessNextMail, GetLatencyDelay())
        else
            d("[FavorMailCleaner] All favor mails deleted.")
            FavorMailCleaner.isScanning = false
            EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_READABLE)
            EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_REMOVED)
        end
    end
end

-- Guard against firing from EVENT_MAIL_OPEN_MAILBOX and EVENT_OPEN_MAILBOX
local function OnMailboxOpened()
    if not FavorMailCleaner.enabled then return end
    if FavorMailCleaner.isScanning then return end
    FavorMailCleaner.isScanning = true
    EVENT_MANAGER:RegisterForEvent("FMC_Mailbox", EVENT_MAIL_READABLE, OnMailReadable)
    EVENT_MANAGER:RegisterForEvent("FMC_Mailbox", EVENT_MAIL_REMOVED,  OnMailRemoved)
    zo_callLater(FindFavorMails, GetLatencyDelay())
end

local function OnMailboxClosed()
    FavorMailCleaner.isScanning = false
    FavorMailCleaner.pendingDelete = {}
    FavorMailCleaner.mailRetryCount = 0
    EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_READABLE)
    EVENT_MANAGER:UnregisterForEvent("FMC_Mailbox", EVENT_MAIL_REMOVED)
end

local function SlashHandler(args)
    args = string.lower(args or "")
    if args == "on" then
        FavorMailCleaner.enabled = true
        d("[FavorMailCleaner] ENABLED")
    elseif args == "off" then
        FavorMailCleaner.enabled = false
        d("[FavorMailCleaner] DISABLED")
    elseif args == "toggle" then
        FavorMailCleaner.enabled = not FavorMailCleaner.enabled
        d("[FavorMailCleaner] " .. (FavorMailCleaner.enabled and "ENABLED" or "DISABLED"))
    else
        d("[FavorMailCleaner] Usage: /fmc on | off | toggle")
    end
end

local function OnAddOnLoaded(_, addonName)
    if addonName ~= "FavorMailCleaner" then return end

    SLASH_COMMANDS["/fmc"] = SlashHandler

    -- EVENT_MAIL_OPEN_MAILBOX fires when mailbox scene loads
    -- listen to EVENT_OPEN_MAILBOX as fallback
    EVENT_MANAGER:RegisterForEvent("FMC_Mailbox", EVENT_MAIL_OPEN_MAILBOX, OnMailboxOpened)
    EVENT_MANAGER:RegisterForEvent("FMC_MailboxOpen", EVENT_OPEN_MAILBOX, OnMailboxOpened)
    EVENT_MANAGER:RegisterForEvent("FMC_MailboxClose", EVENT_CLOSE_MAILBOX, OnMailboxClosed)
end
EVENT_MANAGER:RegisterForEvent("FMC_Loaded", EVENT_ADD_ON_LOADED, OnAddOnLoaded)
