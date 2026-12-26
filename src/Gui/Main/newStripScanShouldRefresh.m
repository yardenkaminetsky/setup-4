function refresh = newStripScanShouldRefresh(run, lastMeasured, lastStatus)
% Automatic GUI frames follow completed fast-axis strips, not individual pixels.
% State changes and terminal results must always expose a partial final strip.
    refresh = ~run.Running || ~strcmp(run.Status,lastStatus) || ...
        (run.Measured ~= lastMeasured && mod(run.Measured,run.Plan.Counts(1)) == 0);
end
