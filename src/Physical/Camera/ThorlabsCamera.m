classdef ThorlabsCamera < handle
    % ThorlabsCamera - minimal driver for a Thorlabs scientific camera
    % (Zelux CS165CU1 / CS165MU, Kiralux, ...) through the ThorCam .NET SDK.
    % The camera free-runs (single-frame software trigger delivered no
    % frames on the CS165CU1); snap() drops every frame that may have
    % started before the call and returns raw sensor counts.
    %
    %   cam = ThorlabsCamera();                                  % first camera found
    %   cam = ThorlabsCamera(struct('serial', '26823', 'exposure_ms', 2));
    %   img = cam.snap();        % H x W double, raw counts (Bayer mosaic on a colour camera)
    %   img = cam.snap(5);       % average of 5 frames
    %   cam.setExposure(0.5);    % ms
    %   cam.autoExpose();        % brightest spot at ~60% of full scale
    %   delete(cam)              % releases the camera (ThorCam can open it again)
    %
    % Close ThorCam first: only one program can hold the camera.
    %
    % Within one MATLAB several ThorlabsCamera objects can use the same
    % camera: a second ThorlabsCamera() while one is open (e.g. by the live
    % camera window, CameraFeed) shares it instead of failing; the camera is
    % really closed when the last of them is deleted. They share the
    % exposure: whoever sets it last sets it for all.
    %
    % Dummy mode (no hardware), for tests:
    %   cam = ThorlabsCamera(struct('dummy', true, 'spotFcn', @() [x y]));
    % draws a Gaussian spot at the pixel position spotFcn returns.
    % spotFcn may return more: [x y brightness widthX widthY stray ringAmp
    % lopX lopY ring2Amp lop2X lop2Y green] - a ring at 5 sigma and one at 9
    % sigma, each brighter towards its (lopX, lopY) (length 1 = all on that
    % side); green = 1: a green laser on the colour sensor (default red).
    %
    % Recording every frame (e.g. during a mirror sweep):
    %   cam.streamStart(); [img, info] = cam.streamNext(); ... cam.streamStop();
    %
    % New code (2026-11-25), written for the piezo-mirror calibration
    % (calibratePiezoMirrors).

    properties (Constant)
        THORCAM_DIR = 'C:\Program Files\Thorlabs\Scientific Imaging\ThorCam\';
    end

    properties (SetAccess = private)
        serial = ''
        model = ''
        isDummy = false
        isColor = false         % true = raw frames are a Bayer mosaic
        bayer = ''              % colour camera: the colours of the top-left 2x2 pixels, row by row
                                % ('rggb', 'bggr', 'grbg' or 'gbrg'); '' = mono. For showing it in colour.
        width = 0               % pixels
        height = 0
        bitDepth = 10
        pixelSize_um = 3.45
        exposure_ms = NaN
    end

    properties
        % Optional @(img, c, q) called after every spot() measurement,
        % e.g. to show it live (SpotLiveView). [] = none.
        onSpot = []
        maxAutoExposure_ms = 200     % spotAuto never sets a longer exposure

    end

    properties (Access = private)
        sdk = []
        cam = []
        dummyCfg = struct()
        regKey = ''             % this object's entry in the shared-camera registry ('' = none)
        strm = []               % while recording (streamStart): struct t0, n
        armT = []               % tic of the last start (Arm): the camera is not stopped within ARM_GUARD_S of it
        expoT = []              % tic of the last exposure change made while the camera ran ([] = its frames are all new)
        expoPrev_ms = NaN       % the exposure before that change
        warnedStale = false     % warned once that frames kept the old exposure
        liveExpo = true         % false: this camera ignored an exposure change while running: stop it for each
        hwBusy = false          % true while a call waits for a frame or starts / stops / restarts the camera
    end

    properties (Constant, Access = private)
        % Both MATLAB crashes of 28 Dec 2026 (access violation in the camera
        % library, on its own thread) came within a second of the camera
        % being stopped right after it had been started. It is now stopped
        % far less often (the exposure changes while it runs) and never
        % within this long of starting it.
        ARM_GUARD_S = 0.5
        % The MATLAB crashes of 29 Dec 2026 (and the one at 21:06 on 28 Dec)
        % came right after the camera sent no frame for 3 s: the reader
        % restarted it, and while it waited (pause) a button's colour check
        % (or the live picture) also waited for the camera and restarted it
        % too. The second start hit a running camera ("Callback cannot be
        % set while the camera is armed") and the camera library crashed
        % MATLAB a second later. Now: waiting for the camera lets no button
        % or timer run (no pause), only one call uses the camera at a time
        % (hwBusy), and a running camera is never started again.
        % Frames the camera keeps for the reader (the oldest dropped beyond
        % it). A recording (streamStart) of up to this many needs no restart.
        QUEUE = 16
    end

    methods
        function obj = ThorlabsCamera(cfg)
            % cfg fields (all optional): serial ('' = first camera found),
            % exposure_ms (1), dummy (false); dummy only: spotFcn, width,
            % height, isColor, sigma_px, countsPerMs.
            if nargin < 1 || isempty(cfg), cfg = struct(); end
            obj.isDummy = logical(ThorlabsCamera.field(cfg, 'dummy', false));
            exposure = ThorlabsCamera.field(cfg, 'exposure_ms', 1);
            if obj.isDummy
                obj.dummyCfg = cfg;
                obj.serial = 'dummy';
                obj.model = 'dummy';
                obj.width = ThorlabsCamera.field(cfg, 'width', 1440);
                obj.height = ThorlabsCamera.field(cfg, 'height', 1080);
                obj.isColor = logical(ThorlabsCamera.field(cfg, 'isColor', true));
                if obj.isColor, obj.bayer = ThorlabsCamera.field(cfg, 'bayer', 'rggb'); end
                obj.exposure_ms = exposure;
                ThorlabsCamera.registry('add', 'dummy', []);
                obj.regKey = 'dummy';
                fprintf('Camera: DUMMY mode, no hardware.\n');
                return
            end
            if isfield(cfg, 'testCam')                % tests only: a stand-in for the .NET camera object
                obj.readInfo(cfg.testCam, 'test');
                obj.cam.MaximumNumberOfFramesToQueue = int32(obj.QUEUE);
                obj.startStream();
                obj.setExposure(exposure);
                return
            end
            obj.open(ThorlabsCamera.toChar(ThorlabsCamera.field(cfg, 'serial', '')));
            obj.setExposure(exposure);
        end

        function delete(obj)
            if ~isempty(obj.strm), try, obj.streamStop(); catch, end, end
            obj.closeHw();
        end

        function streamStart(obj, nQueue)
            % Record: from now on streamNext returns every frame the camera
            % takes, in order (none skipped while the camera's queue of
            % nQueue frames, default 64, does not overflow). Meanwhile the
            % camera counts as in use (the live camera window shows these
            % frames instead of taking its own). End with streamStop; do not
            % call snap / spot in between (they skip queued frames).
            if nargin < 2 || isempty(nQueue), nQueue = 64; end
            obj.strm = struct('t0', tic, 'n', 0, 'lastShown', -inf, 'tDummy', []);
            if ~isempty(obj.regKey), ThorlabsCamera.registry('set', obj.regKey, {'busy', true}); end
            if obj.isDummy, return; end
            guard = obj.holdCamera(); %#ok<NASGU>
            c = obj.cam;
            if obj.isArmed() && double(c.MaximumNumberOfFramesToQueue) >= nQueue
                obj.dropQueued();                     % the queue is big enough: no stop and restart needed
                return
            end
            obj.disarm();
            c.MaximumNumberOfFramesToQueue = int32(nQueue);
            obj.startStream();
        end

        function [img, info] = streamNext(obj, newest)
            % The next frame of a recording (streamStart); newest = true: the
            % newest one, the older ones waiting are thrown away unread
            % (info.dropped = how many; for a live view). img: raw counts
            % (uint16 from the camera, double in dummy mode). info: frameNo
            % (the camera's frame counter: gaps = frames lost), t (s since
            % streamStart when this call got it), tCam (the camera's own time
            % stamp, s, NaN if it gives none), queued (frames still waiting:
            % growing = this caller is slower than the camera), stale (true =
            % taken, or maybe taken, before the last setExposure: its
            % brightness is for the old exposure), exposure_ms (the frame's
            % own exposure if the camera says, else NaN).
            if isempty(obj.strm), error('ThorlabsCamera:stream', 'streamNext needs streamStart first.'); end
            if nargin < 2, newest = false; end
            info = struct('frameNo', NaN, 't', NaN, 'tCam', NaN, 'queued', 0, 'stale', false, 'exposure_ms', NaN, ...
                'dropped', 0);
            if obj.isDummy
                % dummyCfg.realTime: frames come at the camera's pace
                % (exposure + 30 ms read-out), not as fast as asked for
                if ThorlabsCamera.field(obj.dummyCfg, 'realTime', false)
                    period = (obj.exposure_ms + 30) / 1000;
                    if isempty(obj.strm.tDummy), obj.strm.tDummy = tic; obj.strm.nDue = 0; end
                    obj.strm.nDue = obj.strm.nDue + 1;
                    late = toc(obj.strm.tDummy) - obj.strm.nDue * period;
                    if late < 0
                        java.lang.Thread.sleep(round(-1000 * late));
                    elseif late > 0.5 * period                 % a slow reader: frames were lost meanwhile
                        k = floor(late / period);
                        obj.strm.nDue = obj.strm.nDue + k;
                        obj.strm.n = obj.strm.n + k;
                    end
                    info.tCam = obj.strm.nDue * period;
                end
                img = obj.dummyFrame();
                obj.strm.n = obj.strm.n + 1;
                info.frameNo = obj.strm.n;
                info.exposure_ms = obj.exposure_ms;
            else
                guard = obj.holdCamera(); %#ok<NASGU>
                if newest
                    c = obj.cam;
                    while c.NumberOfQueuedFrames > 1 && info.dropped < 100
                        c.GetPendingFrameOrNull();
                        info.dropped = info.dropped + 1;
                    end
                end
                f = obj.nextFrame();
                d = f.ImageData;
                img = reshape(uint16(d.ImageData_monoOrBGR), [double(d.Width_pixels) double(d.Height_pixels)])';
                try, info.frameNo = double(f.FrameNumber); catch, end
                try, info.tCam = ThorlabsCamera.nullable(f.TimeStampRelative_ns_OrNull) / 1e9; catch, end
                [info.stale, info.exposure_ms] = obj.frameStale(f);
                try, info.queued = double(obj.cam.NumberOfQueuedFrames); catch, end
            end
            info.t = toc(obj.strm.t0);
            if ~isempty(obj.regKey) && info.t - obj.strm.lastShown >= 0.2     % for the live camera window, 5 per s
                obj.strm.lastShown = info.t;
                ThorlabsCamera.registry('set', obj.regKey, {'img', double(img), 't', tic});
            end
        end

        function streamStop(obj)
            % End a recording: back to normal single frames.
            if isempty(obj.strm), return; end
            obj.strm = [];
            if ~isempty(obj.regKey), ThorlabsCamera.registry('set', obj.regKey, {'busy', false}); end
            if obj.isDummy || isempty(obj.cam), return; end
            guard = obj.holdCamera(); %#ok<NASGU>
            c = obj.cam;
            if obj.isArmed() && double(c.MaximumNumberOfFramesToQueue) == obj.QUEUE, return; end   % already as normal
            obj.disarm();
            c.MaximumNumberOfFramesToQueue = int32(obj.QUEUE);
            obj.startStream();
        end

        function img = snap(obj, n)
            % One frame (or the mean of n), taken after this call starts.
            if nargin < 2 || isempty(n), n = 1; end
            img = 0;
            for k = 1:n
                img = img + obj.grabOne();
            end
            img = img / n;
        end

        function setExposure(obj, ms)
            % The exposure (ms). Changed while the camera runs: it is not
            % stopped and restarted for it any more (see ARM_GUARD_S); only
            % if the camera refuses that. Frames taken before the change are
            % skipped by snap / spot and marked stale by streamNext.
            if obj.isDummy                     % (dummy option minExposure_ms: the shortest, as a real camera has)
                obj.exposure_ms = max(ms, ThorlabsCamera.field(obj.dummyCfg, 'minExposure_ms', 0));
                return
            end
            guard = obj.holdCamera(); %#ok<NASGU>
            us = round(ms * 1000);
            try
                r = obj.cam.ExposureTimeRange_us;
                us = min(max(us, double(r.Minimum)), double(r.Maximum));
            catch
                us = max(us, 1);
            end
            was = double(obj.cam.ExposureTime_us);
            if us == was, obj.exposure_ms = was / 1000; return; end   % no change: nothing to do
            if obj.isArmed()
                ok = obj.liveExpo;
                if ok
                    try
                        obj.cam.ExposureTime_us = uint32(us);
                    catch                              % this camera wants to be stopped for it
                        ok = false;
                    end
                end
                if ~ok
                    obj.disarm();
                    obj.cam.ExposureTime_us = uint32(us);
                    obj.startStream();
                end
                obj.expoT = tic;
                obj.expoPrev_ms = was / 1000;
            else
                obj.cam.ExposureTime_us = uint32(us);
            end
            obj.exposure_ms = double(obj.cam.ExposureTime_us) / 1000;
        end

        function ms = autoExpose(obj, target)
            % Set the exposure so the spot peak (above the background) is
            % ~target of full scale (default 0.6). Returns the exposure.
            if nargin < 2, target = 0.6; end
            full = 2^obj.bitDepth - 1;
            for it = 1:10
                img = obj.grabOne();
                v = sort(img(:), 'descend');
                pk = (v(5) - median(img(:))) / full;      % 5th brightest: ignores a few hot pixels
                if v(5) >= 0.98 * full
                    want = obj.exposure_ms / 4;
                elseif abs(pk - target) < 0.15 * target
                    break
                else
                    want = obj.exposure_ms * target / max(pk, 0.005);
                end
                was = obj.exposure_ms;
                obj.setExposure(want);
                if obj.exposure_ms == was, break; end          % at the exposure limit
            end
            ms = obj.exposure_ms;
        end

        function [c, q, img] = spotAuto(obj, n)
            % Like spot(), but first corrects the exposure when the spot is
            % saturated (peak >= 90%) or dim (peak < 15% or no clear spot),
            % up to maxAutoExposure_ms. Compare brightness between frames
            % as q.total / q.exposure_ms.
            if nargin < 2 || isempty(n), n = 1; end
            for t = 1:8
                [c, q, img] = obj.spot(n);
                was = obj.exposure_ms;
                if q.peakFrac >= 0.9
                    obj.setExposure(was * 0.5);
                elseif q.peakFrac < 0.15 || q.snr < 10
                    obj.setExposure(min(was * 3, obj.maxAutoExposure_ms));
                else
                    return
                end
                if obj.exposure_ms == was, return; end        % at a limit
            end
        end

        function [c, q, img] = spot(obj, n)
            % Position [x y] (px) of the beam spot in a fresh frame (mean of
            % n frames). q.ok = false, with the reason in q.msg, if the spot
            % is missing, saturated or near the sensor edge.
            if nargin < 2 || isempty(n), n = 1; end
            img = obj.snap(n);
            [c, q] = ThorlabsCamera.spotCentroid(img, obj.isColor, 2^obj.bitDepth - 1);
            q.exposure_ms = obj.exposure_ms;
            q.bayer = obj.bayer;                   % for a live view in colour
            if ~isempty(obj.onSpot)
                try
                    obj.onSpot(img, c, q);
                catch err
                    warning('ThorlabsCamera:onSpot', 'Live view update failed: %s', err.message);
                end
            end
        end

        function disp(obj)
            fprintf('  ThorlabsCamera %s (%s): %dx%d, %d bit, %.2f um pixels, %s, exposure %.3g ms\n', ...
                obj.serial, obj.model, obj.width, obj.height, obj.bitDepth, obj.pixelSize_um, ...
                ThorlabsCamera.pick(obj.isColor, 'colour (Bayer)', 'mono'), obj.exposure_ms);
        end

        function tf = inUse(obj)
            % True while this or another object sharing the camera is
            % taking a frame (e.g. a timer must not start a frame then).
            e = ThorlabsCamera.registry('get', obj.regKey);
            tf = ~isempty(e) && e.busy;
        end

        function [img, age_s, t] = lastFrame(obj)
            % The newest frame any object sharing this camera took, its age
            % (s) and its tic stamp (to tell frames apart). [], Inf, [] if none.
            img = []; age_s = Inf; t = [];
            e = ThorlabsCamera.registry('get', obj.regKey);
            if ~isempty(e) && ~isempty(e.t)
                img = e.img; t = e.t; age_s = toc(e.t);
            end
        end

        function freeStale(obj)
            % Clears the "in use" mark (inUse) that another object sharing
            % this camera left behind when it was deleted or broke off while
            % recording or taking a frame. Only when nothing is taking frames.
            if ~isempty(obj.regKey), ThorlabsCamera.registry('set', obj.regKey, {'busy', false}); end
        end

        function ms = readExposure(obj)
            % The exposure set on the camera now (another object sharing it
            % may have changed it since this one did).
            if ~obj.isDummy && ~isempty(obj.cam)
                try, obj.exposure_ms = double(obj.cam.ExposureTime_us) / 1000; catch, end
            end
            ms = obj.exposure_ms;
        end
    end

    methods (Access = private)
        function open(obj, serial)
            d = obj.THORCAM_DIR;
            if ~isfile([d 'Thorlabs.TSI.TLCamera.dll'])
                error('ThorlabsCamera:sdk', 'ThorCam SDK not found in %s. Install ThorCam (64-bit).', d);
            end
            % The SDK loads its native DLLs and camera modules from the
            % current folder / PATH, so open it from the ThorCam folder.
            if ~contains(lower(getenv('PATH')), lower(d))
                setenv('PATH', [d ';' getenv('PATH')]);
            end
            old = cd(d);
            back = onCleanup(@() cd(old));
            NET.addAssembly([d 'Thorlabs.TSI.TLCamera.dll']);
            NET.addAssembly([d 'Thorlabs.TSI.TLCameraInterfaces.dll']);
            shared = ThorlabsCamera.registry('find', serial);
            if ~isempty(shared)                       % already open in this MATLAB: share it
                obj.sdk = ThorlabsCamera.sdkRef('acquire');
                obj.readInfo(shared.cam, shared.serial);
                ThorlabsCamera.registry('add', shared.serial, shared.cam);
                obj.regKey = shared.serial;
                fprintf('Camera %s (%s): already open in this MATLAB (e.g. by the camera window) - shared.\n', ...
                    obj.serial, obj.model);
                return
            end
            obj.sdk = ThorlabsCamera.sdkRef('acquire');
            try
                list = obj.sdk.DiscoverAvailableCameras();
                found = cell(1, list.Count);
                for k = 1:list.Count, found{k} = char(list.Item(k - 1)); end
                if isempty(found)
                    error('ThorlabsCamera:notFound', 'No Thorlabs camera found (USB plugged in?).');
                end
                if isempty(serial)
                    serial = found{1};
                elseif ~any(strcmp(found, serial))
                    error('ThorlabsCamera:notFound', 'Camera %s not found. Cameras: %s', serial, strjoin(found, ', '));
                end
                try
                    c = obj.sdk.OpenCamera(serial, false);
                catch err
                    error('ThorlabsCamera:open', ['Cannot open camera %s (%s).\n' ...
                        'Close ThorCam (or any other program using the camera) and try again.'], serial, err.message);
                end
                obj.readInfo(c, serial);
                try, c.Gain = c.ConvertDecibelsToGain(0); catch, end   % no gain: linear, least noise
                c.OperationMode = Thorlabs.TSI.TLCameraInterfaces.OperationMode.SoftwareTriggered;
                c.FramesPerTrigger_zeroForUnlimited = uint32(0);       % free-running after one trigger
                c.MaximumNumberOfFramesToQueue = int32(obj.QUEUE);
                obj.startStream();
                ThorlabsCamera.registry('add', serial, c);
                obj.regKey = serial;
            catch err
                obj.closeHw();
                rethrow(err);
            end
            fprintf('Camera %s (%s) connected: %dx%d, %d bit, %.2f um pixels.\n', ...
                obj.serial, obj.model, obj.width, obj.height, obj.bitDepth, obj.pixelSize_um);
        end

        function readInfo(obj, c, serial)
            obj.cam = c;
            obj.serial = serial;
            obj.model = char(c.Model);
            obj.width = double(c.ImageWidth_pixels);
            obj.height = double(c.ImageHeight_pixels);
            obj.bitDepth = double(c.BitDepth);
            obj.pixelSize_um = double(c.SensorPixelWidth_um);
            obj.isColor = strcmpi(char(c.CameraSensorType.ToString()), 'Bayer');
            if obj.isColor
                obj.bayer = 'rggb';
                try
                    switch char(c.ColorFilterArrayPhase.ToString())   % the colour of the top-left pixel
                        case 'BayerRed',             obj.bayer = 'rggb';
                        case 'BayerBlue',            obj.bayer = 'bggr';
                        case 'BayerGreenLeftOfRed',  obj.bayer = 'grbg';
                        case 'BayerGreenLeftOfBlue', obj.bayer = 'gbrg';
                    end
                catch
                end
            end
            try, obj.exposure_ms = double(c.ExposureTime_us) / 1000; catch, end
        end

        function closeHw(obj)
            left = 0;                                 % other objects still using this camera
            if ~isempty(obj.regKey)
                left = ThorlabsCamera.registry('release', obj.regKey);
                obj.regKey = '';
            end
            if ~isempty(obj.cam)
                if left == 0                          % the last one: really close it
                    try, obj.disarm(); catch, end
                    try, obj.cam.Dispose(); catch, end
                end
                obj.cam = [];
            end
            if ~isempty(obj.sdk)
                obj.sdk = [];
                ThorlabsCamera.sdkRef('release');
            end
        end

        function startStream(obj)
            if obj.isArmed(), obj.disarm(); end       % never start a running camera (29 Dec 2026: see ARM_GUARD_S)
            obj.cam.Arm();
            obj.armT = tic;
            obj.expoT = [];                           % a restart drops the frames taken before it
            obj.cam.IssueSoftwareTrigger();
        end

        function disarm(obj)
            % Stops the camera, but not within ARM_GUARD_S of starting it
            % (waits without letting timers or buttons run in between).
            if ~obj.isArmed(), return; end
            if ~isempty(obj.armT)
                t0 = tic;
                while toc(obj.armT) < obj.ARM_GUARD_S && toc(t0) < obj.ARM_GUARD_S
                    java.lang.Thread.sleep(5);
                end
            end
            obj.cam.Disarm();
        end

        function tf = isArmed(obj)
            tf = false;
            try, tf = logical(obj.cam.IsArmed); catch, end
        end

        function dropQueued(obj)
            % frames already waiting in the camera's queue are thrown away
            c = obj.cam;
            for k = 1:100
                if c.NumberOfQueuedFrames <= 0, break; end
                c.GetPendingFrameOrNull();
            end
        end

        function [tf, fe] = frameStale(obj, f)
            % tf = true: frame f was (or may have been) taken before the last
            % exposure change made while the camera ran. fe = the frame's own
            % exposure (ms) if the camera says, else NaN. Frames come in
            % order: once one with the new exposure is seen, the rest are new.
            tf = false; fe = NaN;
            try, fe = ThorlabsCamera.nullable(f.ExposureTime_us_orNull) / 1000; catch, end
            if isempty(obj.expoT), return; end
            if isfinite(fe)
                tf = abs(fe - obj.exposure_ms) > 0.02 * obj.exposure_ms + 0.002;
            else
                % no exposure in the frame: new once it arrives later than a
                % frame started before the change can (both exposures plus
                % two read-outs of ~35 ms, and a margin)
                tf = toc(obj.expoT) < (obj.expoPrev_ms + obj.exposure_ms) / 1000 + 0.12;
            end
            if ~tf, obj.expoT = []; end
        end

        function img = grabOne(obj)
            % One frame. While it is being taken the camera counts as busy
            % for every object sharing it (inUse); afterwards it is kept as
            % the camera's last frame (lastFrame).
            key = obj.regKey;
            if ~isempty(key)
                ThorlabsCamera.registry('set', key, {'busy', true});
                busyOff = onCleanup(@() ThorlabsCamera.registry('set', key, {'busy', false})); %#ok<NASGU>
            end
            if obj.isDummy
                img = obj.dummyFrame();
            else
                guard = obj.holdCamera(); %#ok<NASGU>
                img = obj.grabHw();
                clear guard
            end
            if ~isempty(key), ThorlabsCamera.registry('set', key, {'img', img, 't', tic}); end
        end

        function img = grabHw(obj)
            obj.dropQueued();                         % drop frames already taken
            % The next frame may have started exposing before this call:
            % drop it too and keep the one after - and after it, any frame
            % still taken with the exposure from before the last change.
            obj.nextFrame();
            f = obj.nextFrame();
            for k = 1:8
                if ~obj.frameStale(f), break; end
                if k == 8
                    if ~obj.warnedStale
                        obj.warnedStale = true;
                        warning('ThorlabsCamera:stale', ['Camera %s: frames still come with the exposure ' ...
                            'from before the last change; restarting the camera for it (and for every change from now on).'], ...
                            obj.serial);
                    end
                    obj.liveExpo = false;
                    obj.restartStream();
                    obj.nextFrame();
                end
                f = obj.nextFrame();
            end
            d = f.ImageData;
            w = double(d.Width_pixels);
            h = double(d.Height_pixels);
            img = double(reshape(uint16(d.ImageData_monoOrBGR), [w h]))';
        end

        function f = nextFrame(obj)
            % Wait for the next frame. If none comes in time (USB hiccup,
            % stalled stream), restart the stream and wait again - twice -
            % before giving up.
            c = obj.cam;
            timeout = 3 + 3 * obj.exposure_ms / 1000;
            for attempt = 1:3
                t0 = tic;
                f = c.GetPendingFrameOrNull();
                while isempty(f) && toc(t0) <= timeout
                    java.lang.Thread.sleep(2);        % not pause: no button or timer may use the camera meanwhile
                    f = c.GetPendingFrameOrNull();
                end
                if ~isempty(f), return; end
                if attempt < 3
                    warning('ThorlabsCamera:restart', 'Camera %s: no frame within %.1f s; restarting the stream (%d of 2).', ...
                        obj.serial, timeout, attempt);
                    obj.restartStream();
                end
            end
            error('ThorlabsCamera:timeout', 'Camera %s: no frame within %.1f s, also after restarting the stream twice.', ...
                obj.serial, timeout);
        end

        function restartStream(obj)
            try, obj.disarm(); catch, end
            java.lang.Thread.sleep(300);              % (not pause: see ARM_GUARD_S)
            obj.startStream();
        end

        function release = holdCamera(obj)
            % One user of the camera at a time (see ARM_GUARD_S): a second
            % call while one is still using it fails at once instead of
            % starting or stopping the camera under it.
            if obj.hwBusy
                error('ThorlabsCamera:busy', 'Camera %s is busy (another part of the program is using it).', obj.serial);
            end
            obj.hwBusy = true;
            release = onCleanup(@() obj.freeCamera());
        end

        function freeCamera(obj)
            if isvalid(obj), obj.hwBusy = false; end
        end

        function img = dummyFrame(obj)
            cfg = obj.dummyCfg;
            unplugged = ThorlabsCamera.field(cfg, 'unpluggedFcn', []);   % (tests: true = no frames, as an unplugged camera)
            if isa(unplugged, 'function_handle') && unplugged()
                error('ThorlabsCamera:timeout', 'Camera %s: no frame (unplugged).', obj.serial);
            end
            full = 2^obj.bitDepth - 1;
            spotFcn = ThorlabsCamera.field(cfg, 'spotFcn', @() [obj.width obj.height] / 2);
            p = spotFcn();
            s = ThorlabsCamera.field(cfg, 'sigma_px', 6);
            sx = s; sy = s;
            if numel(p) >= 5, sx = s * p(4); sy = s * p(5); end   % [x y brightness widthX widthY]: elongated spot
            amp = ThorlabsCamera.field(cfg, 'countsPerMs', 400) * obj.exposure_ms;
            if numel(p) >= 3, amp = amp * p(3); end       % spotFcn may return [x y relativeBrightness]
            img = 10 + 3 * randn(obj.height, obj.width);
            ringAmp = 0;
            if numel(p) >= 7, ringAmp = p(7); end
            ring2Amp = 0;
            if numel(p) >= 10, ring2Amp = p(10); end
            r = ceil(5 * max(sx, sy));
            if ringAmp > 0, r = ceil(8 * s); end
            if ring2Amp > 0, r = ceil(12 * s); end
            xs = max(1, floor(p(1)) - r):min(obj.width, ceil(p(1)) + r);
            ys = max(1, floor(p(2)) - r):min(obj.height, ceil(p(2)) + r);
            [X, Y] = meshgrid(xs, ys);
            g = amp * exp(-(X - p(1)).^2 / (2 * sx^2) - (Y - p(2)).^2 / (2 * sy^2));
            if ringAmp > 0                     % [... stray ringAmp lopX lopY]: a ring at 5 sigma, ringAmp x the
                lop = [0 0];                   % peak, brighter towards (lopX, lopY) (|lop| = 1: all on that side)
                if numel(p) >= 9, lop = p(8:9); end
                L = min(1, norm(lop));
                th0 = atan2(lop(2), lop(1));
                R = hypot(X - p(1), Y - p(2));
                TH = atan2(Y - p(2), X - p(1));
                g = g + amp * ringAmp * exp(-(R - 5 * s).^2 / (2 * s^2)) .* (1 + L * cos(TH - th0));
            end
            if ring2Amp > 0                    % [... ring2Amp lop2X lop2Y]: a second ring at 9 sigma, its own lopsidedness
                lop2 = [0 0];
                if numel(p) >= 12, lop2 = p(11:12); end
                L2 = min(1, norm(lop2));
                th2 = atan2(lop2(2), lop2(1));
                R = hypot(X - p(1), Y - p(2));
                TH = atan2(Y - p(2), X - p(1));
                g = g + amp * ring2Amp * exp(-(R - 9 * s).^2 / (2 * s^2)) .* (1 + L2 * cos(TH - th2));
            end
            if obj.isColor                     % Bayer: pixels see the laser line differently
                gain = [1 0.4; 0.4 0.15];      % a red laser on an rggb sensor
                if numel(p) >= 13 && p(13) == 1, gain = [0.08 1; 1 0.12]; end   % [... 1]: a green laser
                g = g .* gain(sub2ind([2 2], mod(Y - 1, 2) + 1, mod(X - 1, 2) + 1));
            end
            if ~isempty(xs) && ~isempty(ys)    % (a spot off the sensor adds nothing)
                img(ys, xs) = img(ys, xs) + g;
            end
            if numel(p) >= 6 && p(6) > 0       % [... stray]: a patch of diagonal stray-light bands, top left
                [Xf, Yf] = meshgrid(1:obj.width, 1:obj.height);
                env = exp(-((Xf - 0.25 * obj.width).^2 + (Yf - 0.3 * obj.height).^2) / (2 * 180^2));
                img = img + p(6) * obj.exposure_ms * env .* (1 + sin(2 * pi * (Xf + 0.6 * Yf) / 70)) / 2;
            end
            img = min(max(round(img), 0), full);
        end
    end

    methods (Static)
        function serials = list()
            % The serial numbers of the Thorlabs cameras connected: those
            % open in this MATLAB first, then those found on USB. Best with a
            % camera already open (the SDK then stays open meanwhile).
            serials = ThorlabsCamera.registry('openKeys');
            d = ThorlabsCamera.THORCAM_DIR;
            if ~isfile([d 'Thorlabs.TSI.TLCamera.dll']), return; end
            if ~contains(lower(getenv('PATH')), lower(d))
                setenv('PATH', [d ';' getenv('PATH')]);
            end
            old = cd(d);
            back = onCleanup(@() cd(old)); %#ok<NASGU>
            NET.addAssembly([d 'Thorlabs.TSI.TLCamera.dll']);
            NET.addAssembly([d 'Thorlabs.TSI.TLCameraInterfaces.dll']);
            sdk = ThorlabsCamera.sdkRef('acquire');
            try
                L = sdk.DiscoverAvailableCameras();
                for k = 1:L.Count, serials{end + 1} = char(L.Item(k - 1)); end %#ok<AGROW>
            catch
            end
            ThorlabsCamera.sdkRef('release');
            serials = unique(serials, 'stable');
        end

        function col = spotColour(img, bayer, c, rPx)
            % The colour of a spot on a colour (Bayer) camera: the mean signal
            % per pixel of the red, green and blue pixels within rPx of c
            % (camera px), each above its own colour's median over the frame.
            % col.rgb = [red green blue]; col.greenRatio = green / the larger
            % of red and blue (a green laser gives several; a red one < 1).
            col = struct('rgb', [NaN NaN NaN], 'greenRatio', NaN);
            if numel(bayer) ~= 4 || ~all(isfinite(c)), return; end
            pat = lower(bayer);
            [h, w] = size(img);
            B = {img(1:2:end, 1:2:end), img(1:2:end, 2:2:end), img(2:2:end, 1:2:end), img(2:2:end, 2:2:end)};
            bg = cellfun(@(b) median(b(:)), B);          % per position in the 2x2 block
            xs = max(1, floor(c(1) - rPx)):min(w, ceil(c(1) + rPx));
            ys = max(1, floor(c(2) - rPx)):min(h, ceil(c(2) + rPx));
            [X, Y] = meshgrid(xs, ys);
            in = hypot(X - c(1), Y - c(2)) <= rPx;
            t = 2 * mod(Y - 1, 2) + mod(X - 1, 2) + 1;   % 1..4: position in the 2x2 block
            v = double(img(ys, xs)) - bg(t);
            m = NaN(1, 4);
            for k = 1:4
                sel = in & t == k;
                if any(sel(:)), m(k) = mean(v(sel)); end
            end
            col.rgb = [mean(m(pat == 'r')), mean(m(pat == 'g')), mean(m(pat == 'b'))];
            col.greenRatio = col.rgb(2) / max(max(col.rgb([1 3])), eps);
        end

        function e = ringEvenness(im, cx, cy, rc, noise)
            % How evenly the light around a spot's core is spread around it.
            % im: background-subtracted picture, (cx, cy) the spot centre and
            % rc its rms radius, in im's pixels. Looks from 3 to 15 core
            % radii out (as far as the sensor allows all round), in 16
            % sectors: e = 1 - |sum S_k exp(i*angle_k)| / sum S_k. Concentric
            % rings give ~1; a fan of fringes on one side (beam clipped
            % off-centre by some aperture) gives much less. NaN when that
            % region holds too little light above the noise to judge (a plain
            % spot without rings). The share that noise adds on average is
            % taken off.
            e = NaN;
            if ~isfinite(cx) || ~isfinite(cy) || ~isfinite(rc) || rc <= 0, return; end
            [h, w] = size(im);
            r1 = 3 * rc;
            r2 = min([15 * rc, cx - 1, cy - 1, w - cx, h - cy]);
            if r2 < r1 + 3, return; end
            xs = max(1, floor(cx - r2)):min(w, ceil(cx + r2));
            ys = max(1, floor(cy - r2)):min(h, ceil(cy + r2));
            [X, Y] = meshgrid(xs - cx, ys - cy);
            R = hypot(X, Y);
            in = R >= r1 & R <= r2;
            v = im(ys, xs);
            nS = 16;
            k = min(nS, floor((atan2(Y(in), X(in)) + pi) / (2 * pi) * nS) + 1);
            S = max(accumarray(k, v(in), [nS 1]), 0);
            tot = sum(S);
            n = nnz(in);
            if tot < 20 * noise * sqrt(n), return; end
            phi = ((1:nS)' - 0.5) / nS * 2 * pi - pi;
            a2 = abs(sum(S .* exp(1i * phi)))^2 - noise^2 * n;     % minus what noise adds on average
            e = 1 - sqrt(max(a2, 0)) / tot;
        end

        function [c, q] = spotCentroid(img, isBayer, fullScale)
            % Thresholded centroid of the brightest spot, in full-resolution
            % pixel coordinates (1 = centre of the first pixel). A Bayer
            % frame is summed into 2x2 super-pixels first, so the colour
            % filter pattern does not bias it.
            % q: ok, msg, snr, peakFrac (brightest pixel / full scale),
            % total (summed counts above background around the spot, for
            % brightness changes), radius (rms radius of the spot, px),
            % roundness (1 = round, smaller = elongated), symmetry (1 =
            % the same after turning it 180 deg, smaller = lopsided),
            % ringEven (1 = the light around the core is spread evenly all
            % round, smaller = more on one side; NaN = too little to judge).
            q = struct('ok', false, 'msg', '', 'snr', 0, 'peakFrac', max(img(:)) / fullScale, ...
                'total', NaN, 'radius', NaN, 'roundness', NaN, 'symmetry', NaN, 'ringEven', NaN, 'rimFrac', NaN);
            if isBayer
                [h, w] = size(img);
                im = img(1:2*floor(h/2), 1:2*floor(w/2));
                im = im(1:2:end, 1:2:end) + im(2:2:end, 1:2:end) + im(1:2:end, 2:2:end) + im(2:2:end, 2:2:end);
                scale = 2;
            else
                im = img;
                scale = 1;
            end
            im = im - median(im(:));
            sm = conv2(im, ones(5) / 25, 'same');         % find the peak on a smoothed copy (hot pixels)
            [pk, idx] = max(sm(:));
            [py, px] = ind2sub(size(sm), idx);
            noise = 1.4826 * median(abs(im(:)));
            q.snr = pk / max(noise, 1e-3);
            r = 40;                                       % half window, (super)pixels
            cx = px; cy = py;
            for pass = 1:2                                % 2nd pass: window centred on the 1st centroid
                xc = round(cx); yc = round(cy);
                y1 = max(yc - r, 1); y2 = min(yc + r, size(im, 1));
                x1 = max(xc - r, 1); x2 = min(xc + r, size(im, 2));
                sub = im(y1:y2, x1:x2);
                thr = 0.2 * max(max(conv2(sub, ones(3) / 9, 'same')));
                wgt = sub - thr;
                wgt(wgt < 0) = 0;
                [X, Y] = meshgrid(x1:x2, y1:y2);
                s = sum(wgt(:));
                cx = sum(wgt(:) .* X(:)) / s;
                cy = sum(wgt(:) .* Y(:)) / s;
                if ~isfinite(cx), break; end
            end
            c = scale * [cx cy] - (scale - 1) / 2;
            q.total = sum(sub(:));
            q.radius = scale * sqrt(sum(wgt(:) .* ((X(:) - cx).^2 + (Y(:) - cy).^2)) / s);
            cxx = sum(wgt(:) .* (X(:) - cx).^2) / s;
            cyy = sum(wgt(:) .* (Y(:) - cy).^2) / s;
            cxy = sum(wgt(:) .* (X(:) - cx) .* (Y(:) - cy)) / s;
            ev = eig([cxx cxy; cxy cyy]);
            q.roundness = sqrt(max(min(ev), 0) / max(max(ev), eps));   % 1 = round, < 1 = elongated
            % evenness: the spot compared with itself turned 180 deg about
            % its centre (1 = symmetric; lopsided / comet-like spots score lower)
            rr = max(3, min(40, round(2.5 * q.radius / scale)));
            xr = round(cx); yr = round(cy);
            if xr - rr >= 1 && yr - rr >= 1 && xr + rr <= size(im, 2) && yr + rr <= size(im, 1)
                w2 = max(im(yr-rr:yr+rr, xr-rr:xr+rr), 0);
                w2r = rot90(w2, 2);
                q.symmetry = 1 - sum(abs(w2(:) - w2r(:))) / max(sum(w2(:)) + sum(w2r(:)), eps);
            end
            % ring evenness: the light around the core (diffraction rings, or
            % the fringes of a beam clipped off-centre)
            q.ringEven = ThorlabsCamera.ringEvenness(im, cx, cy, q.radius / scale, noise);
            % A real spot fades out inside the search window. Stray light or a
            % diffraction pattern (beam clipped) fills it to the border: share
            % of the light in the window's outer 3 rows/columns (sides that
            % are the sensor's own edge do not count).
            bw = 3;
            rim = false(size(sub));
            if y1 > 1, rim(1:bw, :) = true; end
            if y2 < size(im, 1), rim(end-bw+1:end, :) = true; end
            if x1 > 1, rim(:, 1:bw) = true; end
            if x2 < size(im, 2), rim(:, end-bw+1:end) = true; end
            q.rimFrac = sum(wgt(rim)) / max(s, eps);
            edge = min([px - 1, py - 1, size(im, 2) - px, size(im, 1) - py]) * scale;
            if q.peakFrac >= 0.98
                q.msg = 'saturated: attenuate the beam or lower exposure_ms';
            elseif q.snr < 10
                q.msg = sprintf('no clear spot (SNR %.1f): is the beam on the camera?', q.snr);
            elseif q.rimFrac > 0.03
                q.msg = sprintf(['no compact spot: the light fills the search window (%.0f%% at its border): ' ...
                    'stray light, or the beam is clipped / off the camera'], 100 * q.rimFrac);
            elseif edge < 60
                q.msg = sprintf('spot within %d px of the sensor edge', round(edge));
            elseif ~isfinite(cx)
                q.msg = 'centroid failed';
            else
                q.ok = true;
            end
        end
    end

    methods (Static, Hidden)
        function out = registry(action, key, val)
            % Cameras open in this MATLAB, shared between ThorlabsCamera
            % objects. key = serial ('dummy' for all dummy cameras). Entry:
            % cam (.NET camera, [] for dummies), refs (objects using it),
            % busy (a frame is being taken), img / t (last frame, its tic).
            %   e = registry('find', serial)  an open real camera (serial '' = any), [] if none
            %   n = registry('add', key, cam) one more object uses it (creates the entry)
            %   n = registry('release', key)  one less; returns how many are left
            %       registry('set', key, {field, value, ...})
            %   e = registry('get', key)
            %   c = registry('openKeys')      serials of the real cameras open here
            persistent m
            if isempty(m), m = containers.Map('KeyType', 'char', 'ValueType', 'any'); end
            out = [];
            switch action
                case 'find'
                    ks = m.keys;
                    for k = 1:numel(ks)
                        e = m(ks{k});
                        if ~isempty(e.cam) && (isempty(key) || strcmp(ks{k}, key))
                            out = e;
                            out.serial = ks{k};
                            return
                        end
                    end
                case 'add'
                    if m.isKey(key)
                        e = m(key);
                        e.refs = e.refs + 1;
                    else
                        e = struct('cam', val, 'refs', 1, 'busy', false, 'img', [], 't', []);
                    end
                    m(key) = e;
                    out = e.refs;
                case 'release'
                    out = 0;
                    if isempty(key) || ~m.isKey(key), return; end
                    e = m(key);
                    e.refs = e.refs - 1;
                    if e.refs <= 0
                        m.remove(key);
                    else
                        m(key) = e;
                        out = e.refs;
                    end
                case 'set'
                    if isempty(key) || ~m.isKey(key), return; end
                    e = m(key);
                    for k = 1:2:numel(val), e.(val{k}) = val{k + 1}; end
                    m(key) = e;
                case 'get'
                    if ~isempty(key) && m.isKey(key), out = m(key); end
                case 'openKeys'                               % real cameras open in this MATLAB
                    ks = m.keys;
                    out = {};
                    for k = 1:numel(ks)
                        e = m(ks{k});
                        if ~isempty(e.cam), out{end + 1} = ks{k}; end %#ok<AGROW>
                    end
            end
        end
    end

    methods (Static, Access = private)
        function s = sdkRef(action)
            % The SDK may be opened only once per process: share it.
            persistent sdk n
            if isempty(n), n = 0; end
            s = [];
            switch action
                case 'acquire'
                    if isempty(sdk)
                        sdk = Thorlabs.TSI.TLCamera.TLCameraSDK.OpenTLCameraSDK();
                    end
                    n = n + 1;
                    s = sdk;
                case 'release'
                    n = max(n - 1, 0);
                    if n == 0 && ~isempty(sdk)
                        try, sdk.Dispose(); catch, end
                        sdk = [];
                    end
            end
        end

        function v = nullable(x)
            % a number the camera library may leave empty (.NET Nullable): NaN if empty
            v = NaN;
            try
                if isempty(x), return; end
                if isnumeric(x), v = double(x); return; end
                if x.HasValue, v = double(x.Value); end
            catch
            end
        end

        function v = field(s, name, default)
            if isfield(s, name) && ~isempty(s.(name)), v = s.(name); else, v = default; end
        end

        function c = toChar(v)
            if isnumeric(v), c = sprintf('%d', v); else, c = char(v); end
        end

        function v = pick(cond, a, b)
            if cond, v = a; else, v = b; end
        end
    end
end
