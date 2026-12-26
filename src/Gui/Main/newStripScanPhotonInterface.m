function io = newStripScanPhotonInterface(resources)
% Adapter to ALREADY registered ESR hardware. No constructors/IO until Begin.
% No legacy acquisition/reset/checkOverflows routines are used: their shared
% tasks and warning-only overflow handling cannot own a new finite pixel.
% Optional resources inject test doubles; the application uses the registry.
    if nargin < 1; resources = []; end
    pg = []; ps = []; spcm = []; tt = []; counter = [];
    snapshot = []; saved = struct(); oldTrigger = []; oldMode = [];
    tasks = {}; group = []; controls = {};
    touched = false; enableTouched = false; settingsTouched = false;
    safeProgram = false;
    channels = {}; marker = []; markerEnd = []; expected = 0;
    programValid = false; cachedWidths = []; cachedGap = []; cachedLaser = '';
    loadedSequence = [];
    countersSize = 0;
    statistics = struct('Uploads',0,'Reuses',0,'CounterGroups',0,'Batches',0, ...
        'StartRequests',0,'FinishedPolls',0,'FenceRequests',0,'FencePolls',0, ...
        'OverflowChecks',0,'OverflowMs',0,'CounterResetMs',0,'UploadMs',0,'FenceRequestMs',0);
    io = struct('Begin', @begin, 'Enable', @enable, 'Check', @check, ...
        'Arm', @arm, 'Start', @startPulse, 'Finished', @finished, ...
        'Ready', @ready, 'Read', @read, 'Off', @off, 'CloseBatch', @closeBatch, ...
        'CompleteBatch', @completeBatch, 'Statistics', @statisticsSnapshot, ...
        'Fence', @fence, 'FenceReady', @fenceReady, 'Overflows', @overflows, 'End', @release);

    function begin(plan)
        if isempty(resources)
            pg = getObjByName(PulseGenerator.NAME);
            spcm = getObjByName(Spcm.NAME);
        else
            pg = resources.PG; spcm = resources.SPCM;
        end
        assert(~isempty(resources) || isa(pg, 'PulseStreamerNewClass'), 'NewStripScan:PulseStreamer', ...
            'Naive acquisition requires the connected PulseStreamerNewClass used by ESR.');
        assert(~isempty(resources) || isa(spcm, 'SpcmTimeTaggerControlledNiDaqEnabled'), 'NewStripScan:SPCM', ...
            'Naive acquisition requires the existing Time Tagger / NI-DAQ SPCM backend.');
        snapshot = propertiesOf(spcm);
        assert(~spcm.bUseAltCounter, 'NewStripScan:Detector', ...
            'Select a main SPCM counter in the main GUI before using Naive acquisition.');
        tt = snapshot.tt;
        state = propertiesOf(pg);
        ps = state.ps;
        assert(~ps.isStreaming(), 'NewStripScan:Busy', 'Pulse Streamer is already running.');
        aom = 'greenLaser';
        if strcmp(plan.Laser,'Red'); aom = 'STEDLaser'; end
        assert(all(ismember({aom,'detector'}, pg.channelNames())), ...
            'NewStripScan:Channels', 'The selected AOM and detector switches must be configured.');
        for k = 1:plan.ChannelCount
            field = 'timeTaggerCount1ChannelName';
            if strcmp(plan.ChannelNames{k}, 'SPCM2'); field = 'timeTaggerCount2ChannelName'; end
            assert(isfield(snapshot, field) && ~isempty(snapshot.(field)), ...
                'NewStripScan:Detector', '%s is not configured.', plan.ChannelNames{k});
            channels{k} = snapshot.(field);
        end
        marker = snapshot.timeTaggerPGChannelName;
        markerEnd = tt.getInvertedChannel(marker);
        if isempty(resources)
            unused = TimeTaggerWrapper.CHANNEL_UNUSED;
        else
            unused = resources.UnusedChannel;
        end
        assert(markerEnd ~= unused, ...
            'NewStripScan:Marker', 'The configured Pulse Streamer marker has no falling edge.');
        oldTrigger = ps.triggerStart; oldMode = ps.triggerMode;
        fields = {'sequence','userSequence','delayFixed','delayFixedSequence', ...
            'delayFixedSequenceMap','repeats','fixDelays','sequencePeriodMultiple'};
        for k = 1:numel(fields); saved.(fields{k}) = pg.(fields{k}); end
        if isempty(resources); counter = getObjByName(SpcmCounter.NAME); end
        stack = dbstack;
        assert((isempty(counter) || ~counter.isRunning) && ...
            ~any(strcmp({stack.name}, 'SpcmCounter.run')), 'NewStripScan:Busy', ...
            'Pause the live counter and wait for its current read to finish before starting Naive acquisition.');
        % clearTimeTask is private to SpcmCounter. Its public stop path is
        % clearTimeRead; never delete tasks underneath its blocking reader.
        spcm.resetTimeRead(); % Also releases old lifetime/G2 registrations.
        lockControls();
        touched = true;
        ps.constant(OutputState(0,0,0));
        pg.onChannelsBinary = 0;
        settingsTouched = true;
        % Normal rearms automatically, but SOFTWARE still needs one explicit
        % startNow per point. It never starts a second pixel on its own.
        ps.setTrigger(PSTriggerStart.Software, PSTriggerMode.Normal);
        check();
    end
    function enable(tf)
        enableTouched = true; % A failed enable command still requires an OFF attempt.
        spcm.setSPCMEnable(tf);
    end
    function check()
        assert(~isempty(resources) || (isequal(pg, getObjByName(PulseGenerator.NAME)) && ...
            isequal(spcm, getObjByName(Spcm.NAME))), 'NewStripScan:Disconnected', ...
            'Acquisition hardware was disconnected or replaced.');
        assert(isempty(counter) || ~counter.isRunning, 'NewStripScan:Busy', ...
            'Live counter resumed during scan. Point discarded.');
        assert(~spcm.bUseAltCounter, 'NewStripScan:Detector', 'Detector configuration changed during scan.');
        assert(ps.triggerStart == PSTriggerStart.Software && ps.triggerMode == PSTriggerMode.Normal, ...
            'NewStripScan:Trigger', 'Pulse Streamer trigger configuration changed during scan.');
        if programValid
            assert(isscalar(pg.sequence) && pg.sequence == loadedSequence && pg.repeats == 1, ...
                'NewStripScan:Program', 'Pulse program changed during scan.');
        end
    end
    function arm(widths, gap, plan, context)
        expected = numel(widths);
        keepGoing();
        if programValid && isequal(widths,cachedWidths) && gap == cachedGap && strcmp(plan.Laser,cachedLaser)
            statistics.Reuses = statistics.Reuses+1;
        else
            sequence = newStripScanPulseSequence(widths, gap, plan.Laser, pg, @keepGoing);
            keepGoing();
            pg.setSequence(sequence);
            pg.repeats = 1;
            % Finite delays are already compensated. The existing uploader
            % programs an ALL-OFF final state and never starts Software mode.
            phase = tic;
            pg.sendToHardware();
            statistics.UploadMs = statistics.UploadMs+toc(phase)*1000;
            loadedSequence = pg.sequence;
            cachedWidths = widths; cachedGap = gap; cachedLaser = plan.Laser;
            programValid = true;
            statistics.Uploads = statistics.Uploads+1;
        end
        keepGoing();
        if isempty(group) || countersSize ~= expected
            closeBatch();
            group = tt.createMeasurement('SynchronizedMeasurements');
            proxy = group.getTagger();
            for k = 1:numel(channels)
                tasks{k} = tt.createMeasurement('CountBetweenMarkers', ...
                    proxy, channels{k}, marker, markerEnd, expected);
            end
            countersSize = expected;
            statistics.CounterGroups = statistics.CounterGroups+1;
        end
        % Synchronized children start disabled; completed finite counters stop
        % themselves when full. No extra stop/synchronization is needed here.
        % Reset counts AND marker index before restarting. The arm fence still
        % excludes old tags before the next Pulse Streamer trigger.
        phase = tic;
        group.clear(); group.start();
        statistics.CounterResetMs = statistics.CounterResetMs+toc(phase)*1000;
        statistics.Batches = statistics.Batches+1;
        function keepGoing()
            drawnow;
            assert(~context.IsStopped(), 'NewStripScan:Stopped', 'Photon acquisition stopped.');
            context.Check();
            check();
        end
    end
    function startPulse()
        statistics.StartRequests = statistics.StartRequests+1;
        ps.startNow();
    end
    function tf = finished()
        statistics.FinishedPolls = statistics.FinishedPolls+1;
        tf = ps.hasFinished();
    end
    function tf = ready()
        tf = ~isempty(tasks);
        for k = 1:numel(tasks); tf = tf && tasks{k}.ready(); end
    end
    function data = read()
        counts = nan(expected, numel(tasks)); widths = counts;
        for k = 1:numel(tasks)
            c = double(tasks{k}.getData());
            w = double(tasks{k}.getBinWidths());
            assert(numel(c) == expected && numel(w) == expected, ...
                'NewStripScan:Incomplete', 'Time Tagger returned an incomplete vector.');
            counts(:,k) = c(:); widths(:,k) = w(:);
        end
        data = struct('Counts', counts, 'WidthsPs', widths);
    end
    function value = fence()
        phase = tic;
        value = tt.tagger.getFence();
        statistics.FenceRequests = statistics.FenceRequests+1;
        statistics.FenceRequestMs = statistics.FenceRequestMs+toc(phase)*1000;
    end
    function tf = fenceReady(value)
        % The old wrapper drops the return value/timeout: use its existing
        % SDK object directly for a nonblocking, cancellable fence poll.
        statistics.FencePolls = statistics.FencePolls+1;
        tf = tt.tagger.waitForFence(value, 0);
    end
    function value = overflows()
        phase = tic;
        value = tt.getOverflowsAndClear();
        statistics.OverflowChecks = statistics.OverflowChecks+1;
        statistics.OverflowMs = statistics.OverflowMs+toc(phase)*1000;
    end
    function off()
        if touched
            programValid = false; % constant() may discard the reusable stream.
            ps.constant(OutputState(0,0,0));
            pg.onChannelsBinary = 0;
        end
    end
    function completeBatch()
        % Each CountBetweenMarkers stops automatically when its vector fills.
        % Keep its completed buffer intact until the next explicit clear/start.
        assert(ready(), 'NewStripScan:Incomplete', 'Cannot complete an unfinished counting batch.');
    end
    function value = statisticsSnapshot()
        value = statistics;
    end
    function closeBatch()
        failures = {};
        if ~isempty(group)
            try
                group.stop();
            catch err
                failures{end+1} = err.message;
            end
        end
        for k = 1:numel(tasks)
            try
                delete(tasks{k});
            catch err
                failures{end+1} = err.message; %#ok<AGROW>
            end
        end
        tasks = {};
        if ~isempty(group)
            try
                delete(group);
            catch err
                failures{end+1} = err.message;
            end
        end
        group = [];
        countersSize = 0;
        assert(isempty(failures), 'NewStripScan:Cleanup', '%s', strjoin(failures, '; '));
    end
    function release()
        failures = {};
        actions = {@off, @closeBatch, @disable, @replaceProgram, @restoreMetadata, @restoreTrigger};
        for k = 1:numel(actions)
            try
                actions{k}();
            catch err
                failures{end+1} = err.message; %#ok<AGROW>
            end
        end
        for k = 1:numel(controls)
            item = controls{k};
            if isgraphics(item{1}); item{1}.Enable = item{2}; end
        end
        controls = {};
        touched = false;
        settingsTouched = false;
        programValid = false;
        assert(isempty(failures), 'NewStripScan:Cleanup', '%s', strjoin(failures, '; '));
    end
    function disable()
        if enableTouched; spcm.setSPCMEnable(false); end
        enableTouched = false;
    end
    function replaceProgram()
        if ~settingsTouched; return; end
        % Replace the acquisition program by an all-OFF program before
        % restoring a possible external trigger. Never leave a pixel armed.
        pg.setSequence(Sequence(Pulse(1, {})));
        pg.repeats = 1;
        pg.sendToHardware();
        safeProgram = true;
        ps.forceFinal();
        ps.constant(OutputState(0,0,0));
    end
    function restoreMetadata()
        if ~settingsTouched; return; end
        failures = {};
        fields = fieldnames(saved);
        for k = 1:numel(fields)
            if strcmp(fields{k},'repeats') && isempty(saved.repeats); continue; end
            try
                pg.(fields{k}) = saved.(fields{k});
            catch err
                failures{end+1} = err.message; %#ok<AGROW>
            end
        end
        pg.sequenceInMemory = false; % Previous hardware program was overwritten.
        pg.onChannelsBinary = 0;
        assert(isempty(failures), 'NewStripScan:Cleanup', '%s', strjoin(failures, '; '));
    end
    function restoreTrigger()
        if ~settingsTouched; return; end
        assert(safeProgram, 'NewStripScan:Cleanup', ...
            'Could not replace pixel program; external triggering left disabled. Check Pulse Streamer connection.');
        ps.setTrigger(oldTrigger, oldMode);
    end
    function lockControls()
        figures = findall(groot, 'Type', 'figure');
        for f = figures(:)'
            % Motion adapter owns main-window controls; new windows retain
            % their Stop/HALT buttons. Other legacy hardware views are locked.
            if strncmp(f.Tag, 'NV_LAB_', 7) || ~isempty(strfind(f.Name, 'ImageNVC')); continue; end
            items = findall(f, 'Type', 'uicontrol');
            for h = items(:)'
                controls{end+1} = {h, h.Enable}; %#ok<AGROW>
                h.Enable = 'off';
            end
        end
    end
end

function value = propertiesOf(object)
% Same read-only protected-property inspection as the existing stage adapter.
    warningState = warning('off', 'MATLAB:structOnObject');
    cleanup = onCleanup(@() warning(warningState));
    value = struct(object);
end
