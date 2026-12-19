function props = newStripScanStageFlags(props)
% Normalize the copied legacy flags; never write to the stage itself.
% ClassMCS2 leaves forceStop empty before its first HALT. Its existing if []
% checks mean false, while &&/|| require a logical scalar. Preserve that
% empty/0/1 convention and reject malformed flags before any scan movement.
    assert(isstruct(props) && isscalar(props), 'NewStripScan:StageState', ...
        'Expected one MCS2 stage-state snapshot.');
    names = {'forceStop','scanRunning','tiltCorrectionEnable'};
    for k = 1:numel(names)
        name = names{k};
        assert(isfield(props, name), 'NewStripScan:StageState', ...
            'MCS2 state is missing flag %s.', name);
        value = props.(name);
        valid = (isnumeric(value) || islogical(value)) && ...
            (isempty(value) || (isscalar(value) && isreal(value) && ...
            isfinite(value) && (value == 0 || value == 1)));
        assert(valid, 'NewStripScan:StageState', ...
            'MCS2 flag %s must be empty or a scalar 0/1; received %s %s.', ...
            name, class(value), mat2str(size(value)));
        if isempty(value)
            props.(name) = false;
        else
            props.(name) = logical(value);
        end
    end
end
