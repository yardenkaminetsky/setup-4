classdef NewStripScanAcquisition < handle
    % Scan-owned finite counting batches. IO is injectable; construction is inert.
    % The SDK streams tags in the background. Never time a pixel with pause().
    properties
        MaxWindows = 1000
        TimeoutSeconds = 10
    end
    properties (Access = private)
        IO
        Active = false
        Stopped = false
        PositionTime = []
    end
    methods
        function obj = NewStripScanAcquisition(io)
            if nargin < 1; io = newStripScanPhotonInterface(); end
            obj.IO = io;
        end
        function callbacks = interface(obj)
            callbacks = struct('Begin', @(p) obj.begin(p), ...
                'Measure', @(ms,xyz,c) obj.measure(ms,xyz,c), ...
                'Stop', @() obj.stop(), 'End', @() obj.release());
        end
        function begin(obj, plan)
            NewStripScanAcquisition.timing(plan);
            validateattributes(obj.MaxWindows, {'numeric'}, {'scalar','integer','positive','finite'});
            obj.Active = true; % End must clean up even when hardware setup fails.
            obj.Stopped = false;
            obj.PositionTime = [];
            obj.IO.Begin(plan);
            obj.IO.Off();
            obj.IO.Overflows(); % Baseline only; no scan data exist yet.
            obj.IO.Enable(true); % Once per scan, not once per counting window.
        end
        function result = measure(obj, ms, ~, context)
            plan = context.Plan;
            assert(ms == plan.IntegrationMs, 'NewStripScan:Integration', 'Integration snapshot changed.');
            [remaining, window, gap] = NewStripScanAcquisition.timing(plan);
            counts = zeros(1, plan.ChannelCount);
            totalNs = 0; repetitions = 0;
            while remaining > 0
                obj.check(context);
                context.CheckPosition(); % Fresh controller flags/crosshair between batches.
                n = min(obj.MaxWindows, ceil(remaining/window));
                widths = repmat(window, n, 1);
                widths(end) = min(window, remaining-(n-1)*window);
                obj.IO.Arm(widths, gap, plan, context);
                batchCleanup = onCleanup(@() obj.cleanBatch());
                deadline = tic;
                obj.waitFence(context, deadline); % TT started and settings physically active.
                obj.check(context);
                obj.IO.Start(); % Software trigger only AFTER the TT arm fence.
                deadline = tic;
                timeout = obj.TimeoutSeconds + (sum(widths)+n*gap)/1e9;
                while ~obj.IO.Finished()
                    obj.check(context);
                    obj.waitTick(deadline, timeout);
                end
                obj.IO.Off(); % AOM/marker OFF throughout USB drain and transfer.
                deadline = tic;
                obj.waitFence(context, deadline); % Includes the final falling marker.
                obj.check(context);
                assert(obj.IO.Ready(), 'NewStripScan:Incomplete', ...
                    'Time Tagger did not receive every counting window. Point discarded.');
                data = obj.IO.Read();
                expected = repmat(widths*1000, 1, plan.ChannelCount); % TT uses ps.
                assert(isequal(size(data.Counts), size(expected)) && ...
                    isequal(size(data.WidthsPs), size(expected)), ...
                    'NewStripScan:Incomplete', 'Unexpected Time Tagger vector length. Point discarded.');
                validateattributes(data.Counts, {'numeric'}, {'real','finite','nonnegative','integer'});
                % TT20 edges have 6 ns clock granularity; allow clock error too.
                tolerancePs = max(24000, expected*1e-4);
                assert(all(isfinite(data.WidthsPs(:))) && all(data.WidthsPs(:) > 0) && ...
                    all(abs(data.WidthsPs(:)-expected(:)) <= tolerancePs(:)), ...
                    'NewStripScan:GateWidth', 'Missing/incorrect counting gate widths. Point discarded.');
                obj.check(context); % Check overflow AFTER read too; never use the legacy warning-only reader.
                context.CheckPosition();
                counts = counts + sum(double(data.Counts), 1);
                assert(all(counts <= flintmax), 'NewStripScan:CountRange', 'Photon total exceeds exact numeric range.');
                totalNs = totalNs + sum(widths);
                repetitions = repetitions + n;
                remaining = remaining-sum(widths);
                obj.IO.CloseBatch();
                clear batchCleanup % Delete only this batch's measurement objects.
            end
            result = struct('Counts', counts, 'IntegrationMs', totalNs/1e6, ...
                'Windows', repetitions, 'Kcps', counts/(totalNs/1e6));
        end
        function stop(obj)
            obj.Stopped = true;
            if obj.Active; obj.IO.Off(); end
        end
        function release(obj)
            if ~obj.Active; return; end
            obj.Active = false;
            obj.Stopped = true;
            obj.IO.End(); % Adapter attempts every cleanup, even if one command fails.
        end
    end
    methods (Access = private)
        function cleanBatch(obj)
            % An exception must turn light OFF before destroying the counters.
            cleanup = onCleanup(@() obj.IO.CloseBatch());
            obj.IO.Off();
        end
        function check(obj, context)
            assert(obj.Active && ~obj.Stopped && ~context.IsStopped(), ...
                'NewStripScan:Stopped', 'Photon acquisition stopped.');
            context.Check();
            obj.IO.Check();
            if isempty(obj.PositionTime) || toc(obj.PositionTime) >= 0.5
                context.CheckPosition();
                obj.PositionTime = tic;
            end
            assert(obj.IO.Overflows() == 0, 'NewStripScan:Overflow', ...
                'Time Tagger overflow: point discarded; reduce photon rate or increase OFF gap.');
        end
        function waitFence(obj, context, deadline)
            fence = obj.IO.Fence();
            while ~obj.IO.FenceReady(fence)
                obj.check(context);
                obj.waitTick(deadline, obj.TimeoutSeconds);
            end
        end
        function waitTick(~, deadline, timeout)
            assert(toc(deadline) <= timeout, 'NewStripScan:AcquisitionTimeout', ...
                'Timed out waiting for Pulse Streamer/Time Tagger; point discarded.');
            pause(0.01); % GUI polling only; does not define integration or window timing.
        end
    end
    methods (Static)
        function [total, window, gap] = timing(plan)
            total = plan.IntegrationMs*1e6; % All pulse durations are integer ns.
            window = plan.WindowUs*1000;
            gap = plan.GapUs*1000;
            validateattributes([total window gap], {'numeric'}, {'real','finite','positive','<=',flintmax});
            assert(all(abs([total window gap]-round([total window gap])) < 1e-5), ...
                'NewStripScan:Timing', 'Acquisition durations must be whole nanoseconds.');
            total = round(total); window = round(window); gap = round(gap);
            last = mod(total, window);
            assert(window >= 1000 && gap >= 1000 && total >= 1000 && (last == 0 || last >= 1000), ...
                'NewStripScan:Timing', 'ON windows, OFF gaps and the final partial window must be at least 1 us.');
        end
    end
end
