function live = newStripScanMonitorRead(io, snapshot, lease, deviceId, stamp)
% Display-only read sharing. Injectable reads never construct/connect hardware.
% Targets/device state remain actual reads. Scan safety never uses this cache.
    shared = isstruct(snapshot) && isscalar(snapshot) && ~isempty(lease) && ...
        all(isfield(snapshot,{'Lease','DeviceId'})) && ...
        isequal(snapshot.Lease,lease) && isequal(snapshot.DeviceId,deviceId);
    usePosition = shared && all(isfield(snapshot,{'Position','PositionTime'})) && ...
        validVector(snapshot.Position) && fresh(snapshot.PositionTime);
    useState = shared && all(isfield(snapshot,{'ChannelState','StateTime'})) && ...
        validVector(snapshot.ChannelState) && ...
        all(snapshot.ChannelState(:) >= 0 & snapshot.ChannelState(:) <= double(intmax('uint32'))) && ...
        all(snapshot.ChannelState(:) == fix(snapshot.ChannelState(:))) && fresh(snapshot.StateTime);
    live = struct('Position',nan(1,3),'Target',nan(1,3),'State',zeros(1,3,'uint32'), ...
        'PositionOK',false(1,3),'TargetOK',false(1,3),'StateOK',false(1,3), ...
        'PositionTime',stamp,'DeviceState',uint32(0),'DeviceOK',false,'Reads',0);
    for a = 1:3
        if usePosition
            live.Position(a) = snapshot.Position(a);
            live.PositionOK(a) = true;
        else
            [value,ok] = io.Position(a-1);
            live.Position(a) = double(value)*1e-6; % raw pm -> physical um
            live.PositionOK(a) = ok;
            live.Reads = live.Reads+1;
        end
        [value,ok] = io.Target(a-1);
        live.Target(a) = double(value)*1e-6;
        live.TargetOK(a) = ok;
        live.Reads = live.Reads+1;
        if useState
            live.State(a) = uint32(snapshot.ChannelState(a));
            live.StateOK(a) = true;
        else
            [value,ok] = io.State(a-1);
            live.State(a) = typecast(int32(value),'uint32');
            live.StateOK(a) = ok;
            live.Reads = live.Reads+1;
        end
    end
    if usePosition; live.PositionTime = snapshot.PositionTime; end
    [value,live.DeviceOK] = io.Device();
    live.DeviceState = typecast(int32(value),'uint32');
    live.Reads = live.Reads+1;
    function ok = fresh(time)
        ok = isnumeric(time) && isscalar(time) && isreal(time) && isfinite(time);
        if ok
            age = (stamp-time)*86400;
            ok = age >= 0 && age <= 0.25;
        end
    end
end
function ok = validVector(value)
    ok = isnumeric(value) && isreal(value) && numel(value) == 3 && all(isfinite(value(:)));
end
