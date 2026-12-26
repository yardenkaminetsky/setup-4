classdef NewStripScanRunner < handle
    % Point scan state machine. Injected motion/measurement permit hardware-free tests.
    properties (SetAccess = private)
        Plan
        Data
        Counts
        IntegrationMs
        Windows
        IntensityRange
        Measured = 0
        Status = 'Ready'
        Message = ''
        Position = [NaN NaN NaN]
        StartPosition = [NaN NaN NaN]
        Running = false
        LastError = []
        ErrorReport = ''
        Timing = struct('Points',0,'TotalMs',0,'PeriodMs',0,'PublishMs',0, ...
            'MoveMs',0,'PrepareMs',0,'AcquisitionMs',0,'StartupMs',0,'EndMs',0,'WallMs',0,'Last',[])
    end
    properties
        Updated = []
        Finished = []
    end
    properties (Access = private)
        Motion
        Measure
        Acquisition = []
        AcquisitionStarted = false
        Timer = []
        State = 'move'
        Next = 1
        Target
        Sub
        Linear
        PhaseTime
        MoveTime
        InTick = false
        StopRequested = false
        Acquired = false
        PointTime
        LastMoveMs = 0
        LastPrepareMs = 0
        LastPointTime = []
        ReturnRequested = false
        Returning = false
        PointMotionTiming = []
        StartedAt = []
    end
    methods
        function obj = NewStripScanRunner(plan, motion, measure)
            obj.Plan = plan;
            obj.Data = nan([plan.Shape plan.ChannelCount]);
            obj.Counts = nan([plan.Shape plan.ChannelCount]);
            obj.IntegrationMs = nan(plan.Shape);
            obj.Windows = nan(plan.Shape);
            obj.IntensityRange = repmat([Inf -Inf],plan.ChannelCount + double(plan.ChannelCount == 2),1);
            obj.Motion = motion;
            if isstruct(measure)
                obj.Acquisition = measure;
                obj.Measure = measure.Measure;
            else
                obj.Measure = measure;
            end
        end

        function started = start(obj, useTimer)
            if nargin < 2; useTimer = true; end
            assert(~obj.Running && strcmp(obj.Status, 'Ready'), ...
                'NewStripScan:Restart', 'Create a new run for each scan.');
            started = false;
            obj.StartedAt = tic;
            try
                if ~obj.Motion.Begin(obj.Plan); return; end
                obj.Acquired = true;
                if isfield(obj.Motion,'StartPosition')
                    obj.StartPosition = obj.Motion.StartPosition();
                    validateattributes(obj.StartPosition,{'numeric'},{'real','finite','size',[1 3]});
                end
                obj.Running = true;
                obj.Status = 'Scanning';
                obj.InTick = true;
                startup = onCleanup(@() obj.leaveTick());
                if ~isempty(obj.Acquisition)
                    obj.AcquisitionStarted = true; % Also clean a partially failed Begin.
                    obj.Acquisition.Begin(obj.Plan);
                end
                if obj.StopRequested; return; end
                obj.Timing.StartupMs = toc(obj.StartedAt)*1000;
                obj.PhaseTime = tic;
                if useTimer
                    obj.Timer = timer('Name', 'NV_LAB_newStripScanRunner', ...
                        'ExecutionMode', 'fixedSpacing', 'Period', 0.005, 'BusyMode', 'drop', ...
                        'TimerFcn', @(~,~) obj.advance(true,true), ...
                        'ErrorFcn', @(~,~) obj.fail('Scan timer failed.'));
                    start(obj.Timer);
                end
                started = true;
            catch err
                if ~obj.StopRequested || ~strcmp(err.identifier,'NewStripScan:Stopped')
                    obj.fail(err);
                end
            end
        end

        function advance(obj, drainReady, drainStrip)
            % Manual stepping retains one phase per call for diagnostics.
            % The real timer drains ready phases without extra timer delays.
            if nargin < 2; drainReady = false; end
            if nargin < 3; drainStrip = false; end
            if ~obj.Running || obj.InTick; return; end
            obj.InTick = true;
            cleanup = onCleanup(@() obj.leaveTick());
            try
                obj.Motion.Check();
                if obj.StopRequested; return; end
                readyState = [];
                while obj.Running && ~obj.StopRequested
                    proceed = false;
                    switch obj.State
                        case 'move'
                            obj.PointTime = tic;
                            if isfield(obj.Motion,'Statistics'); obj.PointMotionTiming = obj.Motion.Statistics(); end
                            [obj.Target, obj.Sub, obj.Linear] = NewStripScanPlan.point(obj.Plan, obj.Next);
                            obj.LastPrepareMs = 0;
                            if ~isempty(obj.Acquisition) && isfield(obj.Acquisition,'Prepare')
                                obj.Acquisition.Prepare(obj.Plan.IntegrationMs, obj.pointContext());
                                obj.LastPrepareMs = toc(obj.PointTime)*1000;
                                obj.Motion.Check();
                                if obj.StopRequested; return; end
                            end
                            obj.MoveTime = tic;
                            obj.Motion.Move(obj.Target); % Existing move path waits and pumps GUI events.
                            obj.LastMoveMs = toc(obj.MoveTime)*1000;
                            obj.State = 'wait';
                            proceed = true;
                        case {'wait', 'returnWait'}
                            state = obj.readState();
                            obj.Position = state.Position;
                            if ~state.Moving && all(state.InPosition)
                                if strcmp(obj.State, 'returnWait')
                                    if isfield(obj.Motion,'State')
                                        state = obj.Motion.Read(); obj.Position = state.Position;
                                    end
                                    obj.finish('Completed', 'Scan complete; returned to centre.');
                                elseif isempty(obj.Measure)
                                    if isfield(obj.Motion,'State')
                                        state = obj.Motion.Read(); obj.Position = state.Position;
                                    end
                                    obj.finish('Completed', 'Move complete.');
                                else
                                    obj.PhaseTime = tic;
                                    obj.State = 'settle';
                                    proceed = true;
                                end
                            else
                                obj.checkArrivalTimeout(state);
                            end
                            obj.publish();
                        case 'settle'
                            % Settling is separate from the acquisition integration time.
                            if drainReady && toc(obj.PhaseTime) < obj.Plan.SettleMs/1000; return; end
                            state = obj.Motion.Read();
                            obj.Position = state.Position;
                            if state.Moving || ~all(state.InPosition)
                                obj.State = 'wait'; % Wait for the controller, then restart the full settling delay.
                                obj.checkArrivalTimeout(state);
                                return
                            end
                            if toc(obj.PhaseTime) >= obj.Plan.SettleMs / 1000
                                obj.State = 'measure';
                                readyState = state;
                                proceed = true;
                            end
                        case 'measure'
                            if drainReady && ~isempty(readyState)
                                state = readyState; % Same callback, no duplicate hardware snapshot.
                            else
                                state = obj.Motion.Read();
                            end
                            obj.Position = state.Position;
                            if state.Moving || ~all(state.InPosition)
                                obj.State = 'wait';
                                obj.checkArrivalTimeout(state);
                                return
                            end
                            context = obj.pointContext();
                            acquisitionTime = tic;
                            value = obj.Measure(obj.Plan.IntegrationMs, obj.Position, context);
                            acquisitionMs = toc(acquisitionTime)*1000;
                            % Stop during acquisition must never schedule another point.
                            if obj.StopRequested; return; end
                            obj.Motion.Check();
                            indices = obj.Linear + (0:obj.Plan.ChannelCount-1)*obj.Plan.TotalPoints;
                            if isstruct(value)
                                validateattributes(value.Counts, {'numeric'}, ...
                                    {'real','finite','nonnegative','numel',obj.Plan.ChannelCount});
                                validateattributes(value.IntegrationMs, {'numeric'}, {'real','finite','scalar','positive'});
                                validateattributes(value.Windows, {'numeric'}, {'real','finite','scalar','positive','integer'});
                                validateattributes(value.Kcps, {'numeric'}, {'real','finite','numel',obj.Plan.ChannelCount});
                                obj.Counts(indices) = value.Counts;
                                obj.IntegrationMs(obj.Linear) = value.IntegrationMs;
                                obj.Windows(obj.Linear) = value.Windows;
                                value = value.Kcps;
                            end
                            validateattributes(value, {'numeric'}, {'real','finite','numel',obj.Plan.ChannelCount});
                            obj.Data(indices) = value;
                            rangeValues = double(value(:));
                            if obj.Plan.ChannelCount == 2; rangeValues(3) = sum(rangeValues); end
                            obj.IntensityRange(:,1) = min(obj.IntensityRange(:,1),rangeValues);
                            obj.IntensityRange(:,2) = max(obj.IntensityRange(:,2),rangeValues);
                            obj.Measured = obj.Measured + 1;
                            obj.Next = obj.Next + 1;
                            obj.Timing.Points = obj.Measured;
                            obj.Timing.MoveMs = obj.Timing.MoveMs + obj.LastMoveMs;
                            obj.Timing.PrepareMs = obj.Timing.PrepareMs + obj.LastPrepareMs;
                            obj.Timing.AcquisitionMs = obj.Timing.AcquisitionMs + acquisitionMs;
                            lastTiming = struct('MoveMs',obj.LastMoveMs,'PrepareMs',obj.LastPrepareMs,'AcquisitionMs',acquisitionMs, ...
                                'TotalMs',toc(obj.PointTime)*1000);
                            lastTiming.ReadyMs = max(0,lastTiming.TotalMs-obj.LastPrepareMs-obj.LastMoveMs-acquisitionMs);
                            lastTiming.PeriodMs = lastTiming.TotalMs;
                            if ~isempty(obj.LastPointTime); lastTiming.PeriodMs = toc(obj.LastPointTime)*1000; end
                            obj.LastPointTime = tic;
                            if ~isempty(obj.Acquisition) && isfield(obj.Acquisition,'Timing')
                                lastTiming.Acquisition = obj.Acquisition.Timing();
                            end
                            if ~isempty(obj.PointMotionTiming)
                                lastTiming.Motion = newStripScanTimingDelta(obj.Motion.Statistics(),obj.PointMotionTiming);
                            end
                            obj.Timing.Last = lastTiming;
                            obj.Timing.TotalMs = obj.Timing.TotalMs + lastTiming.TotalMs;
                            obj.Timing.PeriodMs = obj.Timing.PeriodMs + lastTiming.PeriodMs;
                            publishTime = tic;
                            obj.publish();
                            obj.Timing.Last.PublishMs = toc(publishTime)*1000;
                            obj.Timing.PublishMs = obj.Timing.PublishMs + obj.Timing.Last.PublishMs;
                            obj.Timing.TotalMs = obj.Timing.TotalMs + obj.Timing.Last.PublishMs;
                            obj.Timing.Last.TotalMs = obj.Timing.Last.TotalMs + obj.Timing.Last.PublishMs;
                            if obj.StopRequested; return; end
                            if obj.Next > obj.Plan.TotalPoints
                                if obj.Plan.ReturnToCentre
                                    obj.Target = obj.Plan.Centre;
                                    obj.MoveTime = tic;
                                    obj.Motion.Move(obj.Target);
                                    obj.State = 'returnWait';
                                else
                                    obj.finish('Completed', 'Scan complete.');
                                end
                            else
                                obj.State = 'move';
                                proceed = drainStrip && mod(obj.Measured,obj.Plan.Counts(1)) ~= 0;
                                if proceed; drawnow limitrate; end % Process Stop/HALT before another command.
                            end
                    end
                    if ~drainReady || ~proceed; break; end
                end
            catch err
                if obj.StopRequested
                    return % leaveTick handles an intentional Stop after this callback unwinds.
                elseif strcmp(err.identifier, 'NewStripScan:Stopped')
                    obj.stop();
                else
                    obj.fail(err);
                end
            end
        end

        function stop(obj, returnToStart)
            if nargin < 2; returnToStart = false; end
            if ~obj.Running; return; end
            if returnToStart && (obj.ReturnRequested || obj.Returning)
                return % Repeated normal Stop is idempotent; HALT/close can abort.
            end
            if ~obj.InTick
                obj.InTick = true;
                cleanup = onCleanup(@() obj.leaveTick());
            end
            if obj.StopRequested
                obj.ReturnRequested = false; % A second Stop/close cancels a pending return.
                try
                    obj.Motion.Stop();
                catch err
                    obj.Message = [obj.Message ' HALT failed: ' err.message];
                end
                return
            end
            obj.ReturnRequested = returnToStart && ~obj.Returning && strcmp(obj.Plan.Mode,'scan') && ...
                all(isfinite(obj.StartPosition)) && isfield(obj.Motion,'StopForReturn') && ...
                isfield(obj.Motion,'PrepareReturn');
            obj.StopRequested = true; % Latch BEFORE any call which may dispatch GUI events.
            obj.Message = 'Stopped; measured data retained.';
            if obj.AcquisitionStarted
                try
                    obj.Acquisition.Stop();
                catch err
                    obj.ReturnRequested = false;
                    obj.Message = [obj.Message ' Acquisition stop: ' err.message];
                end
            end
            try
                if obj.ReturnRequested; obj.Motion.StopForReturn(); else; obj.Motion.Stop(); end
            catch err
                obj.ReturnRequested = false;
                obj.fail(err); % A failed stop command is a real fault, not normal cancellation.
            end
        end

        function fail(obj, message)
            if isa(message, 'MException')
                obj.LastError = message; % Keep the original stack, before cleanup can fail.
                obj.ErrorReport = getReport(message, 'extended', 'hyperlinks', 'off');
                message = message.message;
            end
            obj.StopRequested = true;
            if obj.AcquisitionStarted
                try
                    obj.Acquisition.Stop();
                catch err
                    message = [message ' Acquisition stop: ' err.message];
                end
            end
            if obj.Acquired
                try
                    obj.Motion.Stop();
                catch err
                    message = [message ' HALT failed: ' err.message];
                end
            end
            obj.finish('Failed', message);
        end

        function tf = isStopped(obj)
            tf = obj.StopRequested || obj.Returning || ~obj.Running;
        end

        function delete(obj)
            obj.stop();
            obj.disposeTimer();
        end
    end
    methods (Access = private)
        function context = pointContext(obj)
            context = struct('Plan',obj.Plan,'PointNumber',obj.Next, ...
                'Subscripts',obj.Sub,'IsStopped',@() obj.isStopped(), ...
                'Check',@() obj.Motion.Check(),'CheckPosition',@() obj.checkPointPosition(), ...
                'CheckReadyForTrigger',@() obj.checkPointPosition(true));
        end
        function checkPointPosition(obj, allowRecent)
            if nargin < 2; allowRecent = false; end
            if allowRecent && isfield(obj.Motion,'ReadyState'); state = obj.Motion.ReadyState();
            else; state = obj.readState(); end
            obj.Position = state.Position;
            assert(~state.Moving && all(state.InPosition), 'NewStripScan:AcquisitionMotion', ...
                'Controller lost In position during acquisition. Point discarded.');
        end
        function state = readState(obj)
            if isfield(obj.Motion,'State')
                state = obj.Motion.State();
            else
                state = obj.Motion.Read();
            end
        end
        function checkArrivalTimeout(obj, state)
            % Bound repeated loss of In position without treating encoder noise
            % as movement. The settling allowance is separate from move timeout.
            if toc(obj.MoveTime) > obj.Plan.MoveTimeoutSeconds + obj.Plan.SettleMs / 1000
                error('NewStripScan:Timeout', ...
                    'Timed out waiting for controller readiness: Moving=%d; In position X=%d, Y=%d, Z=%d.', ...
                    state.Moving, state.InPosition(1), state.InPosition(2), state.InPosition(3));
            end
        end
        function leaveTick(obj)
            if obj.StopRequested && obj.Running
                obj.finishStopped();
            end
            obj.InTick = false;
            if isfield(obj.Motion,'Yield'); obj.Motion.Yield(); end
        end
        function finishStopped(obj)
            if obj.ReturnRequested
                try
                    % Drain acquisition's stack first; then force outputs/DAQ
                    % OFF and release counters before allowing return motion.
                    obj.endAcquisition();
                    deadline = tic;
                    while obj.ReturnRequested
                        state = obj.Motion.Read();
                        obj.Position = state.Position;
                        if ~state.Moving; break; end
                        assert(toc(deadline) <= obj.Plan.MoveTimeoutSeconds, ...
                            'NewStripScan:ReturnTimeout','Timed out waiting for the current scan move to finish.');
                        pause(0.005); % Wait for controlled stopping/deceleration, without a HALT latch.
                    end
                    if obj.ReturnRequested
                        obj.Motion.PrepareReturn();
                        obj.ReturnRequested = false;
                        obj.Returning = true;
                        obj.StopRequested = false;
                        obj.Status = 'Returning';
                        obj.Message = 'Scan stopped; returning to the measured scan-start position.';
                        obj.publish();
                        if ~obj.StopRequested
                            deadline = tic;
                            obj.Motion.Move(obj.StartPosition);
                            while ~obj.StopRequested
                                obj.Motion.Check();
                                state = obj.Motion.Read();
                                obj.Position = state.Position;
                                if ~state.Moving && all(state.InPosition)
                                    obj.finish('Stopped','Stopped; returned to scan-start position. Measured data retained.');
                                    return
                                end
                                assert(toc(deadline) <= obj.Plan.MoveTimeoutSeconds, ...
                                    'NewStripScan:ReturnTimeout','Timed out returning to the scan-start position.');
                                obj.publish();
                                pause(0.005); % Cooperative readiness polling; never acquisition timing.
                            end
                        end
                        obj.Message = 'Stopped; return cancelled. Measured data retained.';
                    end
                catch err
                    if ~strcmp(err.identifier,'NewStripScan:Stopped')
                        obj.fail(err);
                        return
                    end
                    obj.Message = 'Stopped; return cancelled by HALT/stop. Measured data retained.';
                end
            end
            obj.ReturnRequested = false;
            obj.finish('Stopped',obj.Message);
        end
        function endAcquisition(obj)
            if ~obj.AcquisitionStarted; return; end
            obj.AcquisitionStarted = false;
            obj.Acquisition.End();
        end
        function publish(obj)
            if ~isempty(obj.Updated); obj.Updated(obj); end
        end
        function finish(obj, status, message)
            endTime = tic;
            obj.Running = false;
            obj.Returning = false;
            obj.Status = status;
            obj.Message = message;
            obj.disposeTimer();
            if obj.AcquisitionStarted
                try
                    obj.endAcquisition();
                catch err
                    obj.Status = 'Failed';
                    obj.Message = [obj.Message ' Acquisition cleanup: ' err.message];
                end
            end
            if obj.Acquired
                obj.Acquired = false;
                try
                    obj.Motion.End();
                catch err
                    obj.Message = [obj.Message ' Cleanup: ' err.message];
                end
            end
            obj.Timing.EndMs = toc(endTime)*1000;
            if ~isempty(obj.StartedAt); obj.Timing.WallMs = toc(obj.StartedAt)*1000; end
            try
                obj.publish();
            catch err
                obj.Message = [obj.Message ' Result update: ' err.message];
            end
            if ~isempty(obj.Finished)
                try
                    obj.Finished(obj);
                catch err
                    obj.Message = [obj.Message ' UI cleanup: ' err.message];
                end
            end
        end
        function disposeTimer(obj)
            if ~isempty(obj.Timer) && isvalid(obj.Timer)
                stop(obj.Timer);
                delete(obj.Timer);
            end
            obj.Timer = [];
        end
    end
end
