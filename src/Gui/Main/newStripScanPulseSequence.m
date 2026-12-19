function sequence = newStripScanPulseSequence(widthsNs, gapNs, laser, pg, keepGoing)
% Finite AOM + counting-marker train, using the existing Sequence/Pulse types.
% Configured on/off delays are compensated as in PulseGenerator, without
% circular folding: guard intervals keep every edge inside this finite train.
    if nargin < 5; keepGoing = []; end
    aom = 'greenLaser';
    if strcmp(laser, 'Red'); aom = 'STEDLaser'; end
    names = {aom, 'detector'};
    delays = zeros(2,2);
    if pg.fixDelays
        for k = 1:2
            [delays(k,1), delays(k,2)] = pg.channelName2Delays(names{k});
        end
    end
    delays = round(delays*1000); % configured us -> ns
    validateattributes(delays, {'numeric'}, {'real','finite'});
    for c = 1:2
        assert(all(widthsNs+delays(c,1)-delays(c,2) >= 8) && ...
            gapNs+delays(c,2)-delays(c,1) >= 8, 'NewStripScan:PulseTiming', ...
            'Configured channel delays eliminate an ON window or OFF gap.');
    end
    guard = max(abs(delays(:)))+1000;
    starts = guard + [0; cumsum(widthsNs(1:end-1)+gapNs)];
    ends = starts+widthsNs;
    times = [0; starts-delays(1,1); ends-delays(1,2); ...
        starts-delays(2,1); ends-delays(2,2); ends(end)+gapNs+guard];
    edges = unique(times);
    assert(all(diff(edges) >= 8), 'NewStripScan:PulseTiming', ...
        'Configured channel delays produce pulses shorter than 8 ns.');
    sequence = Sequence();
    for k = 1:numel(edges)-1
        if mod(k,128) == 0 && ~isempty(keepGoing); keepGoing(); end
        midpoint = (edges(k)+edges(k+1))/2;
        on = false(1,2);
        for c = 1:2
            on(c) = any(midpoint >= starts-delays(c,1) & midpoint < ends-delays(c,2));
        end
        sequence.addEvent((edges(k+1)-edges(k))/1000, names(on));
    end
end
