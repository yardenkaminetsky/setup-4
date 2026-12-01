classdef LaserSourcePDL810 < LaserPartAbstract
    % Wrapper for PicoQuant Sepia PDL-810 using Sepia2_Lib.dll
    % notes:
    % 1. SCM (Safety Controller Module) → lock/unlock, LED states
    % 2. SLM (Laser Driver Module) → intensity, trigger mode, pulse mode, head type

% --- todo ---    
% 1. ask Rotem about:
% canSetEnabled
% canSetValue
% what are they needed for? and later why it is a must (as declared in
% LaserPartAbstract)?
% 2. what name is used for? maybe we can update it after device scan
% 3. verify enable/disable real world state (maybe it is flipped)
% --- end todo ---

    properties
        devIdx = -1;   % Device index assigned by USB scan
        isConnected = false;
        productModel = '';
        serialNumber = '';

        scmSlot = -1;   % Safety Control Module slot ID
        slmSlot = -1;   % Laser Driver Module slot ID

        canSetEnabled = true; % PDL-810 allows laser on/off
        canSetValue   = true; % PDL-810 allows setting intensity
    end

    properties (Constant)
        DLL_ALIAS = 'Sepia2_Lib';
        API_PATH = 'C:\ProgramData\PQLaserDrv\API\Demos\MATLAB';
    end

    methods (Access = private)
        % --- constructor ---
        function obj = LaserSourcePDL810(name)
            if nargin<1
                name = 'PDL-810';
            end
            obj@LaserPartAbstract(name);

            ok = LaserSourcePDL810.ensureDLLLoaded();
            if ~ok
                error('Could not load %s DLL, constructor aborted.');
            end

            % Scan for devices
            %
            % NOTE:
            % This implementation assumes there is only one PDL-810 connected.
            % If multiple devices are present, only the first one found by
            % scanDevices() will be opened.
            %
            % TODO (future extension):
            % - Add support for selecting a device by SerialNumber or Index.
            % - Manage multiple open devices simultaneously.
            %
            devices = LaserSourcePDL810.scanDevices();
            if isempty(devices)
                error('No PDL-810 device found.');
            end
            % Take first device
            dev = devices(1);
            obj.devIdx       = dev.Index;
            obj.productModel = dev.ProductModel;
            obj.serialNumber = dev.SerialNumber;
            
            obj.minValue = 0;
            obj.maxValue = 100;
            obj.units = '%';

            try
                obj.connect;
            catch err
                % We can't communicate with the laser, so what's the point?
                obj.delete
                rethrow(err)
            end

        end
    end

    methods (Access = public)
        % --- connection ---
        function connect(obj)
            %CONNECT Connect to the first available PDL-810 device.

            % Confirm with isDeviceOpen
            if ~obj.isDeviceOpen()
                LaserSourcePDL810.openDevice(obj.devIdx);
                obj.isConnected = true;
                fprintf('Connected to %s, SN=%s at USB index %d\n', ...
                    obj.productModel, obj.serialNumber, obj.devIdx);

                obj.findModules();

                % init laser mode
                obj.setPulseParameters(0,0); % 80Mhz and CW
%                 obj.setPulseParameters(2,1); % 20Mhz and pulsed
%                 obj.setIntensity(15.5); % optional: set initial intensity
                obj.getCurrentStatus();
            else 
                fprintf("Already connected\n");
            end

        end
        function disconnect(obj)
            if obj.devIdx < 0
                return; % no device index assigned
            end

            if obj.isDeviceOpen()
                ret = calllib(obj.DLL_ALIAS, 'SEPIA2_USB_CloseDevice', obj.devIdx);
                if ret ~= 0
                    warning('CloseDevice returned error %d for index %d', ret, obj.devIdx);
                else
                    fprintf('Disconnected device at USB index %d\n', obj.devIdx);
                end
            else
                fprintf('Device at USB index %d was already closed.\n', obj.devIdx);
            end

            obj.isConnected = false;
        end
        function delete(obj)
            try
                obj.disconnect;
            catch
                % ignore cleanup errors
            end
        end
        function tf = isDeviceOpen(obj)
            %ISDEVICEOPEN Query the driver if this device is open
            tf = false;
            if obj.devIdx < 0
                return;
            end
            ok = LaserSourcePDL810.ensureDLLLoaded();
            if ~ok, return; end

            pbIsOpen = libpointer('uint8Ptr', 0);
            ret = calllib(LaserSourcePDL810.DLL_ALIAS, 'SEPIA2_USB_IsOpenDevice', obj.devIdx, pbIsOpen);
            if ret == 0 && pbIsOpen.Value ~= 0
                tf = true;
            end
        end
    end
    methods (Access = public)
        % --- SCM ---
        function [powerLED, laserActiveLED] = getPowerAndLaserLEDs(obj)
            pPower = libpointer('uint8Ptr',0);
            pLaser = libpointer('uint8Ptr',0);
            ret = calllib(obj.DLL_ALIAS,'SEPIA2_SCM_GetPowerAndLaserLEDS', ...
                obj.devIdx, obj.scmSlot, pPower, pLaser);
            if ret~=0, error('GetPowerAndLaserLEDS failed (%d)',ret); end
            powerLED = logical(pPower.Value);
            laserActiveLED = logical(pLaser.Value);
        end
        function locked = getLaserLocked(obj)
            pLocked = libpointer('uint8Ptr',0);
            ret = calllib(obj.DLL_ALIAS,'SEPIA2_SCM_GetLaserLocked', ...
                obj.devIdx, obj.scmSlot, pLocked);
            if ret~=0, error('GetLaserLocked failed (%d)',ret); end
            locked = logical(pLocked.Value);
        end
        function softLocked = getLaserSoftLock(obj)
            pSoft = libpointer('uint8Ptr',0);
            ret = calllib(obj.DLL_ALIAS,'SEPIA2_SCM_GetLaserSoftLock', ...
                obj.devIdx, obj.scmSlot, pSoft);
            if ret~=0, error('GetLaserSoftLock failed (%d)',ret); end
            softLocked = logical(pSoft.Value);
        end
        function setLaserSoftLock(obj, state) % ---  not tested yet ---
            val = uint8(state);
            ret = calllib(obj.DLL_ALIAS,'SEPIA2_SCM_SetLaserSoftLock', ...
                obj.devIdx, obj.scmSlot, val);
            if ret~=0, error('SetLaserSoftLock failed (%d)',ret); end
        end

        % --- SLM ---
        function intensity = getIntensity(obj)
            %GETINTENSITY Query laser output intensity in % (0.0–100.0)
            %
            % Uses SEPIA2_SLM_GetIntensityFineStep (0–1000 per mille units).
            %
            % Returns:
            %   intensity  - current laser output in percent (double)

            if obj.slmSlot < 0
                error('SLM slot not initialized. Did you run connect()?');
            end

            pIntensity = libpointer('uint16Ptr', 0);
            ret = calllib(obj.DLL_ALIAS, 'SEPIA2_SLM_GetIntensityFineStep', ...
                obj.devIdx, obj.slmSlot, pIntensity);
            if ret ~= 0
                error('GetIntensity failed (%d)', ret);
            end

            % Convert 0–1000 (per mille) to percentage
            intensity = double(pIntensity.Value) / 10.0;
            fprintf('Current laser intensity: %.1f %%\n', intensity);
        end
        function setIntensity(obj, intensity)
            % SETINTENSITY Set laser output intensity in % (0.0–100.0)
            %
            % Input:
            %   intensity - desired output power (0–100 percent, percent, floating-point allowed)
            %
            % Uses SEPIA2_SLM_SetIntensityFineStep with range 0–1000 (per mille).

            if obj.slmSlot < 0
                error('SLM slot not initialized. Did you run connect()?');
            end
            if intensity < 0 || intensity > 100
                error('Intensity must be between 0 and 100 percent.');
            end

            % Convert percent → per mille (0–1000)
            val = uint16(round(intensity * 10));

            ret = calllib(obj.DLL_ALIAS, 'SEPIA2_SLM_SetIntensityFineStep', ...
                obj.devIdx, obj.slmSlot, val);
            if ret ~= 0
                error('SetIntensity failed (%d)', ret);
            end
        end
        function [freqModeIdx, pulseMode, headType, freqModeStr, headTypeStr] = getPulseParameters(obj)
            %GETPULSEPARAMETERS Query trigger mode, pulse mode, and head type.
            %
            % Outputs:
            %   freqModeIdx - integer index of frequency/trigger mode
            %   pulseMode   - logical, true if pulse mode enabled, false if CW
            %   headType    - integer code for laser head type
            %   freqModeStr - string description of frequency/trigger mode
            %   headTypeStr - string description of head type

            if obj.slmSlot < 0
                error('SLM slot not initialized. Did you run connect()?');
            end

            pFreq = libpointer('int32Ptr', 0);
            pPulse = libpointer('uint8Ptr', 0);
            pHead  = libpointer('int32Ptr', 0);

            ret = calllib(obj.DLL_ALIAS, 'SEPIA2_SLM_GetPulseParameters', ...
                obj.devIdx, obj.slmSlot, pFreq, pPulse, pHead);
            if ret ~= 0
                error('GetPulseParameters failed (%d)', ret);
            end

            freqModeIdx = pFreq.Value;
            pulseMode   = logical(pPulse.Value); % false = CW, true = pulsed mode
            headType    = pHead.Value;

            % Decode human-readable strings
            cFreq = blanks(32);
            pFreqStr = libpointer('cstring', cFreq);
            [~, cFreq] = calllib(obj.DLL_ALIAS, 'SEPIA2_SLM_DecodeFreqTrigMode', ...
                freqModeIdx, pFreqStr);
            freqModeStr = strtrim(cFreq);


            cHead = blanks(32);
            pHeadStr = libpointer('cstring', cHead);
            [~, cHead] = calllib(obj.DLL_ALIAS, 'SEPIA2_SLM_DecodeHeadType', ...
                headType, pHeadStr);
            headTypeStr = strtrim(cHead);

            if ~pulseMode
                fprintf('Laser is in CW mode\n');
            else
                fprintf('Laser is in pulsed mode\n');
            end
            fprintf('%s',freqModeStr);
            fprintf('%s\n',headTypeStr);

        end
        function setPulseParameters(obj, freqModeIdx, pulseMode)
            % SETPULSEPARAMETERS  Set trigger frequency mode and pulse/CW mode.
            %
            % This wraps the SEPIA2_SLM_SetPulseParameters API call:
            %
            %   int SEPIA2_SLM_SetPulseParameters(
            %       int iDevIdx, int iSlotId,
            %       int iFreqTrigMode, unsigned char bPulseMode);
            %
            % Inputs:
            %   freqModeIdx - integer index of frequency/trigger mode
            %                 (0-based, valid range depends on the laser head)
            %
            %                 Use SEPIA2_SLM_DecodeFreqTrigMode(idx, buffer)
            %                 to convert an index into a descriptive string, e.g.:
            %                   0 → "80 Mhz"
            %                   1 → "40 MHz"
            %                   2 → "20 MHz"
            %                   ...
            %                   6 → "ext rise"
            %                   7 → "ext fall"
            %                 (actual list depends on hardware)
            %
            %   pulseMode   - logical flag for CW/pulsed operation:
            %                   true = pulsed mode
            %                   false = CW (continuous wave) mode
            %
            % Notes:
            %   - Not all trigger modes are valid with all laser heads.
            %   - Call getPulseParameters() afterwards to confirm settings.

            if obj.slmSlot < 0
                error('SLM slot not initialized. Did you run connect()?');
            end

            % Convert logical -> uint8
            modeVal = uint8(pulseMode);

            ret = calllib(obj.DLL_ALIAS, 'SEPIA2_SLM_SetPulseParameters', ...
                obj.devIdx, obj.slmSlot, freqModeIdx, modeVal);
            if ret ~= 0
                error('SetPulseParameters failed (%d)', ret);
            end
        end

        % --- status ---
        function status = getCurrentStatus(obj)
            %GETCURRENTSTATUS Query and print current laser status (intensity + mode)

            % Query intensity (%)
            intensity = obj.getIntensity();

            % Query pulse parameters
            [freqIdx, pulseMode, headType, freqStr, headStr] = obj.getPulseParameters();

            % Pack into struct for easy access
            status = struct();
            status.IntensityPercent = intensity;
            status.FreqModeIndex    = freqIdx;
            status.FreqModeString   = freqStr;
            status.PulseMode        = pulseMode;  % 'CW' or 'Pulsed'
            status.HeadTypeCode     = headType;
            status.HeadTypeString   = headStr;

            % Optional: print nicely
            if pulseMode
                modeStr = 'pulsed';
            else
                modeStr = 'CW';
            end
            fprintf('--- Laser Status ---\n');
            fprintf('Intensity   : %.1f %%\n', intensity);
            fprintf('Mode        : %s \n', modeStr);
            fprintf('Frequency   : %s (Idx %d)\n', freqStr, freqIdx);
            fprintf('Head type   : %s (Code %d)\n', headStr, headType);
        end
    end

    methods (Access = private)
        function findModules(obj)
            % FINDMODULES  Discover hardware modules inside the connected PDL-810.
            %
            % The Sepia2 API treats every device (even a simple PDL-810 box) as
            % a "frame" that can host one or more modules (boards).
            % Examples: SCM (Safety Control), SLM (Laser Driver), SOM (Sync Out).
            %
            % To talk to any module, we first need to build the "module map"
            % and query each entry for its type and slot ID.

            % --- Step 1: Build the module map ---
            % SEPIA2_FWR_GetModuleMap(devIdx, iPerformRestart, piModuleCount)
            %   devIdx        : which device (from scan/open)
            %   iPerformRestart: 1 = force fresh scan of modules
            %   piModuleCount : returns number of modules detected
            piCount = libpointer('int32Ptr',0);
            ret = calllib(obj.DLL_ALIAS,'SEPIA2_FWR_GetModuleMap',obj.devIdx,1,piCount);
            if ret~=0
                error('GetModuleMap failed (%d)',ret);
            end
            moduleCount = piCount.Value;

            % Reset stored slot IDs
            obj.scmSlot = -1;
            obj.slmSlot = -1;

            % --- Step 2: Iterate through modules by map index ---
            for idx = 0:moduleCount-1
                % SEPIA2_FWR_GetModuleInfoByMapIdx(devIdx, iMapIdx, piSlotId, pbIsPrimary, pbIsBackPlane, pbHasUptimeCntr)
                %   -> tells us slot ID and flags for module #idx
                slotId = libpointer('int32Ptr',0);
                pbPrim = libpointer('uint8Ptr',0); % is this a "primary" module?
                pbBP   = libpointer('uint8Ptr',0); % is it a backplane board?
                pbUp   = libpointer('uint8Ptr',0); % does it have an uptime counter?

                calllib(obj.DLL_ALIAS,'SEPIA2_FWR_GetModuleInfoByMapIdx', ...
                    obj.devIdx, idx, slotId, pbPrim, pbBP, pbUp);

                % --- Step 3: Query module type ---
                % SEPIA2_COM_GetModuleType(devIdx, slotId, bIsPrimary, piModTyp)
                %   -> returns numeric module type code (e.g. 64, 112)
                modType = libpointer('int32Ptr',0);
                calllib(obj.DLL_ALIAS,'SEPIA2_COM_GetModuleType', ...
                    obj.devIdx, slotId.Value, pbPrim.Value, modType);

                % --- Step 4: Decode module type abbreviation ---
                % SEPIA2_COM_DecodeModuleTypeAbbr(iModTyp, pcModTypA)
                %   -> converts numeric code into short string ("SCM", "SLM", ...)
                cAbbr = blanks(16);
                pAbbr = libpointer('cstring', cAbbr);
                [~, cAbbr] = calllib(obj.DLL_ALIAS, ...
                    'SEPIA2_COM_DecodeModuleTypeAbbr', ...
                    modType.Value, pAbbr);
                abbr = strtrim(cAbbr);

                % --- Step 5: Print & store slots ---
                fprintf('MapIdx %d slot %d modType=%d abbr="%s"\n', ...
                    idx, slotId.Value, modType.Value, abbr);

                if strcmpi(abbr,'SCM')
                    obj.scmSlot = slotId.Value;
                elseif strcmpi(abbr,'SLM')
                    obj.slmSlot = slotId.Value;
                end
            end

            % --- Step 6: Check we found the expected modules ---
            if obj.scmSlot<0
                warning('No SCM (Safety Control Module) found.');
            else
                fprintf('SCM found at slot %d\n', obj.scmSlot);
            end

            if obj.slmSlot<0
                warning('No SLM (Laser Driver Module) found.');
            else
                fprintf('SLM found at slot %d\n', obj.slmSlot);
            end
        end
    end

    methods(Access = protected)

        % --- LaserPartAbstract required interface ---
        function setEnabledRealWorld(obj, state)
            %SETENABLEDREALWORLD Enable or disable laser output.
            %
            % Input:
            %   state - logical, true = enable laser (unlock), false = disable (soft lock)
            %
            if state
                obj.setLaserSoftLock(false); % 0 = unlocked
            else
                obj.setLaserSoftLock(true);  % 1 = locked
            end
        end

        function tf = getEnabledRealWorld(obj)
            %GETENABLEDREALWORLD Return true if laser is enabled (not locked)
            tf = ~obj.getLaserLocked();
        end

        function setValueRealWorld(obj, val)
            %SETVALUEREALWORLD Set laser output intensity in percent (0–100).
            %
            % Input:
            %   val - desired intensity, percent (0–100)
            %
            obj.setIntensity(val);
        end

        function val = getValueRealWorld(obj)
            %GETVALUEREALWORLD Get current laser output intensity in percent (0–100).
            val = obj.getIntensity();
        end
    end

    methods (Static)
        function ok = ensureDLLLoaded()
            ok = true;

            try
                if ~libisloaded(LaserSourcePDL810.DLL_ALIAS)
                    if ~contains(path, LaserSourcePDL810.API_PATH)
                        addpath(LaserSourcePDL810.API_PATH);
                        fprintf('Added API path: %s\n', LaserSourcePDL810.API_PATH);
                    end
                    dllPath = fullfile(LaserSourcePDL810.API_PATH, 'Sepia2_Lib.dll');
                    fprintf('Loading DLL from: %s\n', dllPath);
                    loadlibrary(dllPath, @mHeader_Sepia2_Lib, 'alias', LaserSourcePDL810.DLL_ALIAS);
                end
            catch ME
                ok = false;
                warning('Failed to load Sepia2 DLL: %s', ME.message);
            end
        end
        function devices = scanDevices()
            ok = LaserSourcePDL810.ensureDLLLoaded();
            if ~ok
                error('Could not load %s DLL, scanDevices aborted.');
            end

            % Prepare result container
            devices = struct('Index', {}, 'ProductModel', {}, 'SerialNumber', {});

            % Buffers
            cProductModelIn   = blanks(36);
            pProductModelIn   = libpointer('voidPtr', [uint8(0) uint8(cProductModelIn)]);
            cSerialNumberIn   = blanks(16);
            pSerialNumberIn   = libpointer('voidPtr', [uint8(0) uint8(cSerialNumberIn)]);
            cProductModelOut  = blanks(36);
            pProductModelOut  = libpointer('voidPtr', [uint8(0) uint8(cProductModelOut)]);
            iProductModelSize = size(cProductModelOut);
            cSerialNumberOut  = blanks(16);
            pSerialNumberOut  = libpointer('voidPtr', [uint8(0) uint8(cSerialNumberOut)]);
            iSerialNumberSize = size(cSerialNumberOut);

            % Search indices 0–7
            for idx = 0:7
                % reset filters (no model/serial filter)
                pProductModelIn.Value(1) = 0;
                pSerialNumberIn.Value(1) = 0;

                % Call DLL
                [ret, pProductModelOut, pSerialNumberOut] = ...
                    calllib(LaserSourcePDL810.DLL_ALIAS, 'SEPIA2_USB_OpenGetSerNumAndClose', ...
                    idx, pProductModelIn, pSerialNumberIn);

                if ret == 0
                    % Decode serial
                    setdatatype(pSerialNumberOut,'uint8Ptr',iSerialNumberSize(1),iSerialNumberSize(2));
                    raw = char(pSerialNumberOut.Value);
                    serial = strtrim(raw(raw~=0));

                    % Decode product model
                    setdatatype(pProductModelOut,'uint8Ptr',iProductModelSize(1),iProductModelSize(2));
                    raw = char(pProductModelOut.Value);
                    model = strtrim(raw(raw~=0));

                    % Store
                    dev.Index = idx;
                    dev.ProductModel = model;
                    dev.SerialNumber = serial;
                    devices(end+1) = dev; %#ok<AGROW>

                    fprintf('Found device at index %d: %s (S/N %s)\n', idx, model, serial);
                end
            end

            if isempty(devices)
                fprintf('No PDL-810 devices found.\n');
            end
        end
        function ret = openDevice(index)
            %OPENDEVICE Open a PDL-810 at given USB index
            ok = LaserSourcePDL810.ensureDLLLoaded();
            if ~ok
                error('Could not load DLL, openDevice aborted.');
            end

            % Prepare dummy input pointers (required by API, but we ignore outputs)
            cProductModelIn = blanks(36);
            pProductModelIn = libpointer('voidPtr',[uint8(0) uint8(cProductModelIn)]);
            cSerialNumberIn = blanks(16);
            pSerialNumberIn = libpointer('voidPtr',[uint8(0) uint8(cSerialNumberIn)]);

            % Open the device
            [ret, ~, ~] = calllib(LaserSourcePDL810.DLL_ALIAS, ...
                'SEPIA2_USB_OpenDevice', ...
                index, pProductModelIn, pSerialNumberIn);

            if ret ~= 0 && ret ~= -9005  % -9005 = already open
                error('SEPIA2_USB_OpenDevice failed at index %d (error %d)', index, ret);
            end

            fprintf('Device at index %d opened successfully.\n', index);
        end
        function obj = create(name, jsonStruct)
            %CREATE Factory method for PDL-810
            %
            %   name       - string name of the device
            %   jsonStruct - configuration struct from JSON
            %
            % Note: Unlike Katana, PDL-810 doesn’t require a COM port.

            missingField = FactoryHelper.usualChecks(jsonStruct, {}); % no required fields
            if ~isnan(missingField)
                EventStation.anonymousError( ...
                    'While trying to create a source part for laser "%s", could not find "%s" field. Aborting', ...
                    name, missingField);
            end

            obj = LaserSourcePDL810(name);
        end
    end
end
