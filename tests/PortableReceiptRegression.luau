--!strict
-- Requires the real NexusReceipts module loaded by the portable harness.
local receiptPassed, receiptFailed = 0, 0
local function receiptTest(name, callback)
	local ok, err = pcall(callback)
	if ok then receiptPassed += 1; print("PASS", name) else receiptFailed += 1; print("FAIL", name, err) end
end

local function newReceiptFixture()
	Enum.ProductPurchaseDecision = {PurchaseGranted = "GRANTED", NotProcessedYet = "RETRY"}
	local session = profile({DetectDirectChanges = false})
	assert(session:SetDefault("ProcessedReceipts", {}))
	local store = session.Store
	local fakePlayer = {UserId = 42}
	services.Players.GetPlayerByUserId = function(_, id)
		return id == 42 and fakePlayer or nil
	end
	store.GetSession = function(_, who)
		return who == fakePlayer and session or nil
	end
	local saved = true
	local saves = 0
	session.SaveAsync = function(_self, priority)
		assert(priority == "critical")
		saves += 1
		if not saved then return false, "NETWORK_ERROR" end
		return true
	end
	local service = NexusReceipts.new(store, {
		[111] = function(data)
			data.Coins += 50
		end,
	})
	return service, session, function(value) saved = value end, function() return saves end
end

receiptTest("Receipt grants exactly once in a live session", function()
	local service, session, _, saves = newReceiptFixture()
	local receipt = {PlayerId = 42, ProductId = 111, PurchaseId = "receipt-1"}
	assert(service:ProcessReceipt(receipt) == "GRANTED")
	assert(service:ProcessReceipt(receipt) == "GRANTED")
	assert(session.Data.Coins == 60 and session.Data.ProcessedReceipts["receipt-1"] == true)
	assert(saves() == 2)
end)

receiptTest("Ambiguous critical save retries without granting twice", function()
	local service, session, setSaved = newReceiptFixture()
	local receipt = {PlayerId = 42, ProductId = 111, PurchaseId = "receipt-2"}
	setSaved(false)
	assert(service:ProcessReceipt(receipt) == "RETRY")
	assert(session.Data.Coins == 60)
	setSaved(true)
	assert(service:ProcessReceipt(receipt) == "GRANTED")
	assert(session.Data.Coins == 60)
end)

receiptTest("Unknown products and invalid receipt IDs are never granted", function()
	local service, session = newReceiptFixture()
	assert(service:ProcessReceipt({PlayerId = 42, ProductId = 222, PurchaseId = "no"}) == "RETRY")
	assert(service:ProcessReceipt({PlayerId = 42, ProductId = 111, PurchaseId = ""}) == "RETRY")
	assert(session.Data.Coins == 10)
end)

receiptTest("Malformed receipt ledger never acknowledges or saves a purchase", function()
	local service, session, _, saves = newReceiptFixture()
	session.Data.ProcessedReceipts = "invalid"
	local receipt = {PlayerId = 42, ProductId = 111, PurchaseId = "malformed"}
	assert(service:ProcessReceipt(receipt) == "RETRY")
	assert(session.Data.Coins == 10 and saves() == 0)
	session.Data.ProcessedReceipts = {}
	assert(service:ProcessReceipt(receipt) == "GRANTED")
	assert(session.Data.Coins == 60 and saves() == 1)
end)

receiptTest("Corrupt existing receipt entry fails closed, then recovers", function()
	local service, session, _, saves = newReceiptFixture()
	local receipt = {PlayerId = 42, ProductId = 111, PurchaseId = "bad-entry"}
	session.Data.ProcessedReceipts["bad-entry"] = false
	assert(service:ProcessReceipt(receipt) == "RETRY")
	assert(session.Data.Coins == 10 and saves() == 0)
	session.Data.ProcessedReceipts["bad-entry"] = nil
	assert(service:ProcessReceipt(receipt) == "GRANTED")
	assert(session.Data.Coins == 60 and saves() == 1)
end)

receiptTest("Explicit grant rejection cannot acknowledge or persist receipt", function()
	local service, session, _, saves = newReceiptFixture()
	service.Grants[111] = function(draft)
		draft.Coins += 999
		return false
	end
	local receipt = {PlayerId = 42, ProductId = 111, PurchaseId = "rejected-grant"}
	assert(service:ProcessReceipt(receipt) == "RETRY")
	assert(session.Data.Coins == 10 and session.Data.ProcessedReceipts["rejected-grant"] == nil and saves() == 0)
	service.Grants[111] = function(draft) draft.Coins += 50 end
	assert(service:ProcessReceipt(receipt) == "GRANTED")
	assert(session.Data.Coins == 60 and saves() == 1)
end)

receiptTest("One million deterministic mixed receipt decisions preserve exactly-once safety", function()
	local service, session, _, saves = newReceiptFixture()
	local completed = {PlayerId = 42, ProductId = 111, PurchaseId = "stress-grant"}
	local corrupt = {PlayerId = 42, ProductId = 111, PurchaseId = "stress-corrupt"}
	local unknown = {PlayerId = 42, ProductId = 999, PurchaseId = "stress-unknown"}
	local invalid = {PlayerId = 42, ProductId = 111, PurchaseId = ""}
	assert(service:ProcessReceipt(completed) == "GRANTED")
	session.Data.ProcessedReceipts["stress-corrupt"] = "invalid"
	local seed = 20261211
	local duplicateCalls = 0
	for i = 1, 1000000 do
		seed = (seed * 48271) % 2147483647
		local choice = seed % 4
		if choice == 0 then
			duplicateCalls += 1
			assert(service:ProcessReceipt(completed) == "GRANTED", "Duplicate changed at iteration " .. i)
		elseif choice == 1 then
			assert(service:ProcessReceipt(corrupt) == "RETRY", "Corrupt entry acknowledged at iteration " .. i)
		elseif choice == 2 then
			assert(service:ProcessReceipt(unknown) == "RETRY", "Unknown product acknowledged at iteration " .. i)
		else
			assert(service:ProcessReceipt(invalid) == "RETRY", "Invalid ID acknowledged at iteration " .. i)
		end
	end
	assert(session.Data.Coins == 60, "Repeated receipts granted extra currency")
	assert(session.Data.ProcessedReceipts["stress-grant"] == true)
	assert(session.Data.ProcessedReceipts["stress-corrupt"] == "invalid")
	assert(saves() == duplicateCalls + 1, "Invalid receipts caused persistence")
	print("Receipt deterministic stress decisions: 1000000 checked", "seed", seed, "duplicates", duplicateCalls)
end)

print(string.format("v9 receipt tests: %d passed, %d failed", receiptPassed, receiptFailed))
assert(receiptFailed == 0, "Receipt regressions failed")
