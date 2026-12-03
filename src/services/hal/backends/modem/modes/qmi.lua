local fibers = require "fibers"
local exec = require "fibers.io.exec"
local sleep = require "fibers.sleep"
local scope = require "fibers.scope"
local op = require "fibers.op"

local modem_types = require "services.hal.types.modem"
local process_flags = require "services.hal.backends.modem.process_flags"

local RF_BAND_TIMEOUT_S = 5

-- ---@param status string?
-- ---@return string card_status
-- ---@return string error
-- local function parse_slot_status(status)
--     if not status or status == "" then
--         return "", "Command closed"
--     end

--     local card_state = status:match("Card state:%s*'([^']+)'")
--     if not card_state then
--         return "", "could not parse card state"
--     end

--     if card_state == "present" then
--         return "present", ""
--     end

--     return "absent", ""
-- end

--- Parses the output of a sim slot status entry
---@param status string?
---@return string card_status
---@return string error
local function parse_slot_status(status)
	if not status or status == "" then
		return "", "Command closed"
	end
	for card_status, slot_status in status:gmatch("Card status:%s*(%S+).-Slot status:%s*(%S+)") do
		if slot_status == "active" then
			return card_status, ""
		end
	end

	return "", 'could not parse (no active slot or invalid string format)'
end

---@param identity ModemIdentity
---@return string?
---@return string?
---@return string error
local function read_home_network_info(identity)
	local st, _, result_or_err = fibers.run_scope(function()
		local cmd = exec.command {
			"qmicli", "-p", "-d", identity.mode_port, "--nas-get-home-network",
			stdin = "null",
			stdout = "pipe",
			stderr = "stdout"
		}
		local out, status, code, _, err = fibers.perform(cmd:combined_output_op())
		if status ~= "exited" or code ~= 0 then
			error("Failed to execute qmicli command: --nas-get-home-network, reason: " .. tostring(err))
		end

		local mcc = out:match("MCC:%s+'(%d+)'")
		local mnc = out:match("MNC:%s+'(%d+)'")
		if not mcc or not mnc then
			error("Failed to parse qmicli output: " .. tostring(out))
		end

		return { mcc = mcc, mnc = mnc }
	end)

	if st == "ok" then
		return result_or_err.mcc, result_or_err.mnc, ""
	end
	return nil, nil, result_or_err or "Unknown error"
end

---@param identity ModemIdentity
---@return string?
---@return string error
local function read_gid1(identity)
	local st, _, gid1_or_err = fibers.run_scope(function()
		local cmd = exec.command {
			"qmicli", "-p", "-d", identity.mode_port, "--uim-read-transparent=0x3F00,0x7FFF,0x6F3E",
			stdin = "null",
			stdout = "pipe",
			stderr = "stdout"
		}
		local out, status, code, _, err = fibers.perform(cmd:combined_output_op())
		if status ~= "exited" or code ~= 0 then
			error("Failed to execute qmicli command: --uim-read-transparent, reason: " .. tostring(err))
		end

		local gid1 = out:match("%s+(%S+)%s*$")
		if not gid1 then
			error("Failed to parse qmicli output: " .. tostring(out))
		end

		return gid1:gsub(":", "")
	end)

	if st == "ok" then
		return gid1_or_err, ""
	end
	return nil, gid1_or_err or "Unknown error"
end

---@param out string?
---@return string?
---@return string error
local function parse_spn(out)
	if not out or out == "" then
		return nil, "Command closed"
	end

	-- Do not fall back to "Operator Name" or PLMN/NITZ names: those describe
	-- the network, whereas MVNO APN records must match the SIM's SPN.
	local service_provider_section = out:match("Service Provider Name:?%s*\n(.-)\n%S")
		or out:match("Service Provider Name:?%s*\n(.*)$")
	local spn = service_provider_section
		and service_provider_section:match("Name%s*:%s*'([^']+)'")
	if not spn then
		return nil, "Failed to parse qmicli Service Provider Name: " .. tostring(out)
	end
	return spn, ""
end

---@param identity ModemIdentity
---@return string?
---@return string error
local function read_spn(identity)
	local st, _, spn_or_err = fibers.run_scope(function()
		local cmd = exec.command {
			"qmicli", "-p", "-d", identity.mode_port, "--nas-get-operator-name",
			stdin = "null",
			stdout = "pipe",
			stderr = "stdout"
		}
		local out, status, code, _, err = fibers.perform(cmd:combined_output_op())
		if status ~= "exited" or code ~= 0 then
			error("Failed to execute qmicli command: --nas-get-operator-name, reason: " .. tostring(err))
		end

		local spn, parse_err = parse_spn(out)
		if not spn then error(parse_err) end
		return spn
	end)

	if st == "ok" then
		return spn_or_err, ""
	end
	return nil, spn_or_err or "Unknown error"
end

---@param identity ModemIdentity
---@return string?
---@return string error
local function read_rf_band_info(identity)
	-- Race the entire child scope, including EOF handling, process exit and
	-- cleanup. Racing combined_output_op directly loses its timer after EOF.
	local which, st, _, band_or_err = fibers.perform(op.named_choice {
		response = scope.run_op(function()
			local cmd = exec.command {
				"qmicli", "-p", "-d", identity.mode_port, "--nas-get-rf-band-info",
				stdin = "null",
				stdout = "pipe",
				stderr = "stdout"
			}
			local out, status, code, _, err = fibers.perform(cmd:combined_output_op())
			if status ~= "exited" or code ~= 0 then
				error("Failed to execute qmicli command: --nas-get-rf-band-info, reason: " .. tostring(err))
			end

			local active_band_class = out:match("Active Band Class:%s*'([^']+)'")
			if not active_band_class then
				error("Failed to parse qmicli output: " .. tostring(out))
			end
			return active_band_class
		end),
		timeout = sleep.sleep_op(RF_BAND_TIMEOUT_S),
	})
	if which == 'timeout' then return nil, 'rf_band_timeout' end
	if st == "ok" then return band_or_err, "" end
	return nil, band_or_err or "Unknown error"
end

---@param info ModemSimInfo
---@param spn string?
---@param spn_err string
---@param gid1 string?
---@param gid_err string
---@return ModemSimInfo?
---@return string error
local function sim_info_with_qmi_fields(info, spn, spn_err, gid1, gid_err)
	if spn_err ~= "" then
		spn = nil
	end
	if gid_err ~= "" then
		gid1 = nil
	end

	return modem_types.new.ModemSimInfo(
		info.sim,
		info.iccid,
		info.imsi,
		gid1,
		info.sim_lock,
		info.sim_lock_retries,
		info.modem_state,
		spn
	)
end

local function add_mode_funcs(ModemBackend)
	---@cast ModemBackend ModemBackend
	local base_read_network_info = ModemBackend.read_network_info
	local base_read_sim_info = ModemBackend.read_sim_info

	---@return boolean ok
	---@return string error
	function ModemBackend:start_sim_presence_monitor()
		if self.sim_present then
			return false, "Already monitoring sim presence"
		end

		local cmd = exec.command {
			"qmicli", "-p", "-d", self.identity.mode_port, "--uim-monitor-slot-status",
			stdin = "null",
			stdout = "pipe",
			stderr = "stdout",
			flags = process_flags.owned_monitor_flags(),
		}

		local stdout, err = cmd:stdout_stream()
		if not stdout then
			return false, "Failed to start QMI monitor: " .. tostring(err)
		end
		self.sim_present = {
			cmd = cmd,
			stdout = stdout
		}
		return true, ""
	end

	---Stop the long-running QMI SIM presence monitor.
	---@param timeout number?
	---@return Op
	function ModemBackend:stop_sim_presence_monitor_op(timeout)
		return op.guard(function()
			local rec = self.sim_present
			self.sim_present = nil

			if not rec then
				return op.always(true, "")
			end

			if rec.stdout then
				pcall(function() rec.stdout:terminate("modem_sim_monitor_stop") end)
			end

			if not rec.cmd then
				return op.always(true, "")
			end

			return rec.cmd:shutdown_op(timeout or 1.0):wrap(function(status, _code, _sig, err)
				if status == "exited" or status == "signalled" then
					return true, ""
				end
				return false, err or ("SIM monitor shutdown failed: " .. tostring(status))
			end)
		end)
	end

	---@param timeout number?
	---@return boolean ok
	---@return string error
	function ModemBackend:stop_sim_presence_monitor(timeout)
		return fibers.perform(self:stop_sim_presence_monitor_op(timeout))
	end

	---@return Op
	function ModemBackend:wait_for_sim_present_op()
		return op.guard(function()
			return scope.run_op(function(s)
					if not self.sim_present then
						return false, "Sim presence monitor not started"
					end
					while true do
						local chunk = s:perform(self.sim_present.stdout:read_line_op({
							terminator = "Slot status: active",
							keep_terminator = true,
						}))

						if not chunk then
							return false, "Stream closed"
						end

						local card_status, parse_err = parse_slot_status(chunk)
						if parse_err == "" and card_status ~= "" then
							local sim_present = card_status == "present"
							return sim_present, ""
						end
					end
				end)
				:wrap(function(st, _, ...)
					if st == 'ok' then
						return ...
					elseif st == 'cancelled' then
						return false, "cancelled"
					else
						return false, (... or "QMI monitor failed")
					end
				end)
		end)
	end

	---@return boolean sim_present
	function ModemBackend:wait_for_sim_present()
		return fibers.perform(self:wait_for_sim_present_op())
	end

	---@return boolean sim_present
	---@return string error
	function ModemBackend:is_sim_present()
		local st, _, present_or_err = fibers.run_scope(function()
			local cmd = exec.command {
				"qmicli", "-p", "-d", self.identity.mode_port, "--uim-get-slot-status",
				stdin = "null",
				stdout = "pipe",
				stderr = "stdout"
			}
			local out, status, code, _, err = fibers.perform(cmd:combined_output_op())
			if status ~= "exited" or code ~= 0 then
				error("Failed to execute qmicli command: " .. tostring(err))
			end

			local state, parse_err = parse_slot_status(out)
			if parse_err ~= "" then
				error("Failed to parse qmicli output: " .. tostring(parse_err))
			end
			return state == 'present'
		end)

		if st == "ok" then
			return present_or_err, ""
		end
		return false, present_or_err or "Unknown error"
	end

	---@param cooldown number?
	---@return boolean ok
	---@return string error
	function ModemBackend:trigger_sim_presence_check(cooldown)
		local st, _, err = fibers.run_scope(function()
			local errors = {}
			cooldown = cooldown or 1
			local cmd = exec.command {
				"qmicli", "-p", "-d", self.identity.mode_port, "--uim-sim-power-off=1",
				stdin = "null",
				stdout = "pipe",
				stderr = "stdout",
				flags = process_flags.owned_monitor_flags(),
			}
			local _, status, code, _, power_err = fibers.perform(cmd:combined_output_op())
			if status ~= "exited" or code ~= 0 then
				table.insert(errors, "Failed to execute qmicli power off command: " .. tostring(power_err))
			end

			sleep.sleep(cooldown)

			local cmd_on = exec.command {
				"qmicli", "-p", "-d", self.identity.mode_port, "--uim-sim-power-on=1",
				stdin = "null",
				stdout = "pipe",
				stderr = "stdout",
				flags = process_flags.owned_monitor_flags(),
			}
			local _, status_on, code_on, _, err_on = fibers.perform(cmd_on:combined_output_op())
			if status_on ~= "exited" or code_on ~= 0 then
				table.insert(errors, "Failed to execute qmicli power on command: " .. tostring(err_on))
			end

			if #errors > 0 then
				error(table.concat(errors, ";\n"))
			end
		end)

		return st == "ok", err or ""
	end

	---@return ModemNetworkInfo?
	---@return string error
	function ModemBackend:read_network_info()
		local info, err = base_read_network_info(self)
		if not info then
			return nil, err
		end

		local mcc, mnc, network_err = read_home_network_info(self.identity)
		if network_err ~= "" then
			return nil, network_err
		end

		return modem_types.new.ModemNetworkInfo(info.operator, info.access_techs, mcc, mnc)
	end

	-- Band telemetry must never be awaited by the network identifiers used to
	-- select an APN. It is collected independently by the HAL snapshot emitter.
	---@return ModemRadioInfo?
	---@return string error
	function ModemBackend:read_radio_info()
		local active_band_class, err = read_rf_band_info(self.identity)
		if err ~= "" then return nil, err end
		return modem_types.new.ModemRadioInfo(active_band_class)
	end

	---@return ModemSimInfo?
	---@return string error
	function ModemBackend:read_sim_info()
		local info, err = base_read_sim_info(self)
		if not info then
			return nil, err
		end

		local spn, spn_err = read_spn(self.identity)
		local gid1, gid_err = read_gid1(self.identity)
		return sim_info_with_qmi_fields(info, spn, spn_err, gid1, gid_err)
	end
end

return {
	add_mode_funcs = add_mode_funcs,
	_test = {
		parse_spn = parse_spn,
		sim_info_with_qmi_fields = sim_info_with_qmi_fields,
	},
}
