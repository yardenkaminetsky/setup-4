function policy = newStripScanMonitorPolicy(legacyScanning, newLease, moving, tick, idleEvery)
% Read-only observation is separate from the manual movement interlock.
    flags = {legacyScanning,newLease,moving};
    for k = 1:numel(flags)
        value = flags{k};
        assert((isnumeric(value) || islogical(value)) && isscalar(value) && ...
            isreal(value) && isfinite(value) && (value == 0 || value == 1), ...
            'NewStripScan:MonitorState', 'Monitor flags must be scalar 0/1 values.');
    end
    validateattributes(tick, {'numeric'}, {'real','finite','scalar','integer','nonnegative'});
    validateattributes(idleEvery, {'numeric'}, {'real','finite','scalar','integer','positive'});
    policy = struct('ScanActive', logical(legacyScanning || newLease), ...
        'ReadLive', logical(~legacyScanning || newLease), ...
        'PollNow', logical(legacyScanning || newLease || moving || mod(tick,idleEvery) == 0));
end
