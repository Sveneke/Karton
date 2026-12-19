--!strict
--[[
	Signal

	Minimal in-process event for communication between modules on the same side
	(e.g. MatchService fires RoundEnded, EconomyService listens).
	For client <-> server communication use Net instead.
]]

export type Connection = {
	Connected: boolean,
	Disconnect: (self: Connection) -> (),
}

export type Signal<T...> = {
	Connect: (self: Signal<T...>, callback: (T...) -> ()) -> Connection,
	Once: (self: Signal<T...>, callback: (T...) -> ()) -> Connection,
	Fire: (self: Signal<T...>, T...) -> (),
	DisconnectAll: (self: Signal<T...>) -> (),
}

local Signal = {}
Signal.__index = Signal

function Signal.new<T...>(): Signal<T...>
	local self = setmetatable({ _listeners = {} :: { [any]: (T...) -> () } }, Signal)
	return self :: any
end

function Signal:Connect(callback)
	local listeners = self._listeners
	local connection = { Connected = true }
	function connection.Disconnect(conn)
		conn.Connected = false
		listeners[conn] = nil
	end
	listeners[connection] = callback
	return connection
end

function Signal:Once(callback)
	local connection
	connection = self:Connect(function(...)
		connection:Disconnect()
		callback(...)
	end)
	return connection
end

function Signal:Fire(...)
	for _, callback in self._listeners do
		task.spawn(callback, ...)
	end
end

function Signal:DisconnectAll()
	table.clear(self._listeners)
end

return Signal
