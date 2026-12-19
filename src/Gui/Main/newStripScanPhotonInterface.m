function io = newStripScanPhotonInterface()
% Adapter to ALREADY registered ESR hardware. No constructors/IO until Begin.
% No legacy acquisition/reset/checkOverflows routines are used: their shared
% tasks and warning-only overflow handling cannot own a new finite pixel.
    pg = []; ps = []; spcm = []; tt = []; counter = [];
    snapshot = []; saved = struct(); oldTrigger = []; oldMode = [];
    tasks = {}; group = []; controls = {};
    touched = false; enableTouched = false; settingsTouched = false;
    safeProgram = false;
    channels = {}; marker = []; markerEnd = []; expected = 0;
    io = struct('Begin', @begin, 'Enable', @enable, 'Check', @check, ...
        'Arm', @arm, 'Start', @startPulse, 'Finished', @finished, ...
        'Ready', @ready, 'Read', @read, 'Off', @off, 'CloseBatch', @closeBatch, ...
        'Fence', @fence, 'FenceReady', @fenceReady, 'Overflows', @overflows, 'End', @release);

    function begin(plan)
        pg = getObjByName(PulseGenerator.NAME);
        spcm = getObjByName(Spcm.NAME);
        assert(isa(pg, 'PulseStreamerNewClass'), 'NewStripScan:PulseStreamer', ...
            'Naive acquisition requires the connected PulseStreamerNewClass used by ESR.');
        assert(isa(spcm, 'SpcmTimeTaggerControlledNiDaqEnabled'), 'NewStripScan:SPCM', ...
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
        assert(markerEnd ~= TimeTaggerWrapper.CHANNEL_UNUSED, ...
            'NewStripScan:Marker', 'The configured Pulse Streamer marker has no falling edge.');
        oldTrigger = ps.triggerStart; oldMode = ps.triggerMode;
        fields = {'sequence','userSequence','delayFixed','delayFixedSequence', ...
            'delayFixedSequenceMap','repeats','fixDelays','sequencePeriodMultiple'};
        for k = 1:numel(fields); saved.(fields{k}) = pg.(fields{k}); end
        counter = getObjByName(SpcmCounter.NAME);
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
        ps.setTrigger(PSTriggerStart.Software, PSTriggerMode.Single);
        check();
    end
    function enable(tf)
        enableTouched = true; % A failed enable command still requires an OFF attempt.
        spcm.setSPCMEnable(tf);
    end
    function check()
        assert(isequal(pg, getObjByName(PulseGenerator.NAME)) && ...
            isequal(spcm, getObjByName(Spcm.NAME)), 'NewStripScan:Disconnected', ...
            'Acquisition hardware was disconnected or replaced.');
        assert(isempty(counter) || ~counter.isRunning, 'NewStripScan:Busy', ...
            'Live counter resumed during scan. Point discarded.');
        assert(~spcm.bUseAltCounter, 'NewStripScan:Detector', 'Detector configuration changed during scan.');
        assert(ps.triggerStart == PSTriggerStart.Software && ps.triggerMode == PSTriggerMode.Single, ...
            'NewStripScan:Trigger', 'Pulse Streamer trigger configuration changed during scan.');
    end
    function arm(widths, gap, plan, context)
        closeBatch();
        expected = numel(widths);
        sequence = newStripScanPulseSequence(widths, gap, plan.Laser, pg, @keepGoing);
        keepGoing();
        pg.setSequence(sequence);
        pg.repeats = 1;
        % Finite delays already compensated by the helper, using configured
        % channel delays. Public sendToHardware avoids the blocking pg.run().
        pg.sendToHardware(); % Software-triggered: upload does NOT start it.
        keepGoing();
        group = tt.createMeasurement('SynchronizedMeasurements');
        proxy = group.getTagger();
        for k = 1:numel(channels)
            tasks{k} = tt.createMeasurement('CountBetweenMarkers', ...
                proxy, channels{k}, marker, markerEnd, expected);
        end
        group.stop(); group.clear(); group.start();
        function keepGoing()
            drawnow;
            assert(~context.IsStopped(), 'NewStripScan:Stopped', 'Photon acquisition stopped.');
            context.Check();
            check();
        end
    end
    function startPulse()
        ps.startNow();
    end
    function tf = finished()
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
        value = tt.tagger.getFence();
    end
    function tf = fenceReady(value)
        % The old wrapper drops the return value/timeout: use its existing
        % SDK object directly for a nonblocking, cancellable fence poll.
        tf = tt.tagger.waitForFence(value, 0);
    end
    function value = overflows()
        value = tt.getOverflowsAndClear();
    end
    function off()
        if touched
            ps.constant(OutputState(0,0,0));
            pg.onChannelsBinary = 0;
        end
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
