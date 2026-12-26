function timing = newStripScanTimingReport(run)
% Read-only report of an existing run. Never connects to or queries hardware.
    if nargin < 1
        setup = findall(groot,'-depth',1,'Type','figure','Tag','NV_LAB_stripScanWindow');
        assert(~isempty(setup),'NewStripScan:Timing','Open the Strip scan setup to inspect its existing run.');
        run = getappdata(setup(1),'ScanRun');
        assert(~isempty(run),'NewStripScan:Timing','No scan has been started in this setup.');
    end
    timing = run.Timing;
    fprintf('\nStrip scan timing | %s | %s | %d/%d points\n', ...
        run.Plan.Acquisition,run.Status,run.Measured,run.Plan.TotalPoints);
    fprintf('Runner elapsed %.1f ms | startup %.1f ms | final cleanup %.1f ms\n', ...
        number(timing,'WallMs'),number(timing,'StartupMs'),number(timing,'EndMs'));
    if timing.Points < 1
        fprintf('No complete point is available for timing.\n');
        return
    end
    fprintf('Mean point interval %.1f ms (excludes startup/return/cleanup)\n',timing.PeriodMs/timing.Points);
    last = timing.Last;
    fprintf('Last point: prepare %.1f | move %.1f | readiness/settle %.1f | acquire %.1f | publish %.1f ms\n', ...
        number(last,'PrepareMs'),number(last,'MoveMs'),number(last,'ReadyMs'), ...
        number(last,'AcquisitionMs'),number(last,'PublishMs'));
    if isfield(last,'Motion')
        m = last.Motion;
        fprintf('Stage direct reads: %.0f state + %.0f position | gaps %.1f | property RPC %.1f ms\n', ...
            number(m,'StateReads'),number(m,'PositionReads'),number(m,'CommandGapMs'),number(m,'PropertyRpcMs'));
        fprintf('Native moves %.0f | native Move elapsed %.1f ms | software checks %.0f / %.1f ms\n', ...
            number(m,'NativeMoves'),number(m,'NativeMoveMs'),number(m,'Checks'),number(m,'CheckMs'));
        if isfield(m,'NativeMovesByAxis'); fprintf('Native axis commands [X Y Z]: %s\n',mat2str(m.NativeMovesByAxis)); end
        fprintf('Native Move includes additional reference/mode/move/status calls and drawnow callbacks.\n');
    end
    if isfield(last,'Acquisition') && isstruct(last.Acquisition)
        a = last.Acquisition;
        fprintf('Acquisition: prepare %.1f | arm wait %.1f | trigger RPC %.1f | finish wait %.1f | data wait %.1f | read %.1f ms\n', ...
            number(a,'PrepareMs'),number(a,'ArmFenceMs'),number(a,'StartMs'), ...
            number(a,'FinishMs'),number(a,'DrainMs'),number(a,'ReadMs'));
        fprintf('Stage checks inside acquisition %.1f ms (already included above)\n',number(a,'PositionMs'));
        if isfield(a,'HardwarePoint')
            h = a.HardwarePoint;
            fprintf('Point hardware: triggers %.0f | finished polls %.0f | fences %.0f / %.0f polls | uploads %.0f\n', ...
                number(h,'StartRequests'),number(h,'FinishedPolls'),number(h,'FenceRequests'), ...
                number(h,'FencePolls'),number(h,'Uploads'));
            fprintf('TT reset %.1f | fence request %.1f | overflow checks %.0f / %.1f | upload %.1f ms\n', ...
                number(h,'CounterResetMs'),number(h,'FenceRequestMs'), ...
                number(h,'OverflowChecks'),number(h,'OverflowMs'),number(h,'UploadMs'));
        end
    end
    fprintf('Detail fields overlap; do not sum them. Startup includes any confirmation dialog.\n\n');
end
function value = number(data, name)
    value = NaN;
    if isstruct(data) && isfield(data,name) && isnumeric(data.(name)) && isscalar(data.(name))
        value = data.(name);
    end
end
