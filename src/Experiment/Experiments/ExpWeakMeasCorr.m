classdef ExpWeakMeasCorr < Experiment
    % Weak measurement correlation
    
    properties (Constant)
        NAME = 'Weak Measurement Correlation';
    end
    
    properties
        % All of the parameters must have a set function, and when they are
        % changed, the parameter obj.changeFlag needs to be set to true
        % (unless the change is minor and the experiment can continue
        % running);
        projection      % projection orientation - 1 for z or  0 for x (Sz or Sz operator)
        theta           % Initial state of experiment (angle of Bloch vector [rad] around y axis)
        piTime          % in us, according to Rabi experiment
        frequency       % in MHz
        amplitude       % in dBm
        tau_pre         % in us
        tau_post        % in us
        tauProbe
        nChannels
        constantTime    % logical
        weakDetectionDuration % in us
        param_idx
        weakValue
        weakSterr
        strongValue
        strongSterr
        correlation
        correlationNorm
        tau             % in us
        M1max
        M1min
        M2max
        M2min
        NormContrast


    end
    
    %%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
    methods
function obj = ExpWeakMeasCorr(MWChannel)
            obj@Experiment(ExpWeakMeasCorr.NAME);
            obj.parameterName = 'taus (weak detection duration)';
            
            % First, get a frequency generator
            if exist('MWChannel', 'var')
                sg = getObjByName(SignalGenerator.NAME);
                if ~iscell(MWChannel)
                    MWChannel = {MWChannel};
                end
                                % validate the MWChannel exists

                for i = 1:length(MWChannel)
                    if ischar(MWChannel{i})
                        tf = cellfun(@(s) strcmp(s.pgChannelName, MWChannel{i}), sg.FGchannels);
                    else
                        tf = cellfun(@(s) s.pgChannelNumber == MWChannel{i}, sg.FGchannels);
                    end
                    if tf == 0
                        error('No frequency generator found');
                    end
                end
                obj.MWChannel = MWChannel;
            end


%         function obj = ExpWeakMeasCorr(FG, MWChannel)
%             obj@Experiment(ExpWeakMeasCorr.NAME);
%             obj.parameterName = 'taus';
%             
% %            First, get a frequency generator
%             if exist('MWChannel', 'var')
%                 obj.MWChannel = MWChannel;
%             end
%             if exist('FG', 'var')
%                 obj.givenFG = FG;
%             else
%                 FG = [];
%             end
%             obj.freqGenName = obj.getFgName(FG);
% 
% %             %%% To use MW2 comment the aboove block and unomment the block
% %             %%% below. make sure to pass the amplitude and frequency as a
% %             %%% 2d vector, e.g. frequency=[2870,2870], amplitude=[-10,-10]
%             if ~exist('FGs', 'var')
%                 fgCell = FrequencyGenerator.getFG();
%                 if fgCell{1}.numChannels == 2 || length(fgCell) == 1
%                     obj.freqGenName = fgCell{1}.name;
%                 else
%                     obj.freqGenName = cellfun(@(fg)fg.name, fgCell(1:end), 'UniformOutput' ,0);
%                 end
%             else
%                 obj.freqGenName = obj.getFgName(FGs);
%             end
            
            obj.repeats = 10000;
            obj.averages = 1000;
            obj.nChannels=1;
            obj.frequency = 2870; %in MHz
            obj.amplitude = -5; % in dBm
            obj.tau_pre = 0.05; % in us
            obj.tau_post = 0.1; % in us
            obj.tauProbe = 0.02; % weak measurement probing duration
            obj.constantTime = true;
            obj.weakDetectionDuration = 0.01:0.02:0.3;  %0.005:0.001:0.05; % in us (the running parameter)
            obj.piTime = 0.035;
            obj.theta = 0;
            obj.projection = 0;  % Sz default, for Sx insert 1
%             obj.weakValue = zeros(1, size(obj.weakDetectionDuration));
            
            obj.detectionDuration = 0.25; % detection window, in us
            obj.referenceDetectionDuration = 5; % in us. Detection duration of the reference read
            obj.laserInitializationDuration = 15; % laser initialization in pulsed experiments

            obj.displayType1 = 'Weak Signal';
            obj.displayType2 = 'Both Signals';
            obj.isPlotAlternateAvailable = true;
            
            obj.mCurrentXAxisParam = ExpParamDoubleVector('Time', [], [], StringHelper.MICROSEC, obj.NAME);
            obj.signalParam = ExpResultDoubleVector('FL', [], [], 'Normalized', obj.NAME);
% Correlation array 05.05.2025
            obj.correlation = zeros(length(obj.weakDetectionDuration), obj.averages);

            % Normalized correlations
            obj.M1max = 0.42;
            obj.M1min = 0.34;
            obj.M2max = 1;
            obj.M2min = 0.9;
            obj.NormContrast = 0.1;
            obj.correlationNorm =  zeros(length(obj.weakDetectionDuration), obj.averages);

        end
    end
    
    %% Setters
    methods
        function set.projection(obj, newVal) % newVal is in dBm
            checkBoolean(obj, newVal)
            % If we got here, then newVal is OK.
            obj.projection = newVal;
            obj.changeFlag = true;
        end
        
        function set.theta(obj, newVal)
            % If we got here, then newVal is OK.
            obj.theta = newVal;
            obj.changeFlag = true;
        end

            
        function set.correlation(obj,newVal)
            obj.correlation = newVal;
            obj.changeFlag = true;

        end

        function set.correlationNorm(obj,newVal)
            obj.correlationNorm = newVal;
            obj.changeFlag = true;

        end

        function set.piTime(obj, newVal)
            checkTimeScalar(obj, newVal)
            % If we got here, then newVal is OK.
            obj.piTime = newVal;
            obj.changeFlag = true;
        end

        function set.M1max(obj, newVal)
            checkTimeScalar(obj, newVal)
            % If we got here, then newVal is OK.
            obj.M1max = newVal;
            obj.changeFlag = true;
        end

        function set.M1min(obj, newVal)
            checkTimeScalar(obj, newVal)
            % If we got here, then newVal is OK.
            obj.M1min = newVal;
            obj.changeFlag = true;
        end

        function set.NormContrast(obj, newVal)
            checkTimeScalar(obj, newVal)
            % If we got here, then newVal is OK.
            obj.NormContrast = newVal;
            obj.changeFlag = true;
        end

        function set.M2max(obj, newVal)
            checkTimeScalar(obj, newVal)
            % If we got here, then newVal is OK.
            obj.M2max = newVal;
            obj.changeFlag = true;
        end

        function set.M2min(obj, newVal)
            checkTimeScalar(obj, newVal)
            % If we got here, then newVal is OK.
            obj.M2min = newVal;
            obj.changeFlag = true;
        end

        function set.frequency(obj, newVal) % newVal is in MHz
            checkFrequencyVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.frequency = newVal;
            obj.changeFlag = true;
        end

        function set.weakValue(obj, newVal) % newVal is in MHz
            checkFrequencyVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.weakValue = newVal;
            obj.changeFlag = true;
        end

        function set.weakSterr(obj, newVal) % newVal is in MHz
            checkFrequencyVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.weakSterr = newVal;
            obj.changeFlag = true;
        end   

        function set.strongValue(obj, newVal) % newVal is in MHz
            checkFrequencyVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.strongValue = newVal;
            obj.changeFlag = true;
        end

        function set.strongSterr(obj, newVal) % newVal is in MHz
            checkFrequencyVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.strongSterr = newVal;
            obj.changeFlag = true;
        end        
        
        function set.amplitude(obj, newVal) % newVal is in dBm
            checkAmplitude(obj, newVal)
            % If we got here, then newVal is OK.
            obj.amplitude = newVal;
            obj.changeFlag = true;
        end
        
        function set.tau_pre(obj, newVal) % newVal is in us
            checkTimeVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.tau_pre = newVal;
            obj.changeFlag = true;
        end

        function set.tau_post(obj, newVal) % newVal is in us
            checkTimeVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.tau_post = newVal;
            obj.changeFlag = true;
        end

        function set.tauProbe(obj, newVal) % newVal is in us
            checkTimeScalar(obj, newVal)
            % If we got here, then newVal is OK.
            obj.tauProbe = newVal;
            obj.changeFlag = true;
        end
        
        function set.constantTime(obj, newVal)
            checkBoolean(obj, newVal)
            % If we got here, then newVal is OK.
            obj.constantTime = newVal;
            obj.changeFlag = true;
        end

        function set.param_idx(obj, newVal)
            checkTimeVector(obj, newVal)
            % If we got here, then newVal is OK.
            obj.param_idx = newVal;
            obj.changeFlag = true;
        end
        
    end
    
    methods
        function totalParamNum = getTotalNumberOfParams(obj)
            totalParamNum = length(obj.weakDetectionDuration);
        end
    end
    
    %% Overridden from Experiment
    methods (Access = protected)
       function prepare(obj)
            % Initialize devices (SPCM, PulseGenerator, etc.)
            
            % Sequence
            %%% Useful parameters for what follows
            initDuration = obj.laserInitializationDuration - obj.detectionDuration;
            obj.detectionPeriodsPerRepeat = 3; % weak signal, signal, reference
            obj.runsPerPerform = 1;
            checkDetectionDuration(obj, obj.detectionDuration); % The mode might have changed; before running, we check obj.detectionDuration again.
            lastDelay = Experiment.DEFAULT_LAST_DELAY;
            
            MW = obj.MWChannel;
            %tau=obj.weakDetectionDuration(end);
            %%% Creating the sequence
            S = Sequence;
           
            
            % state MW initialization (theta pulse)
            S.addEvent(obj.piTime * obj.theta / pi,        MW,                         'initPulse')               % MW state initialization
               
            S.addEvent(0.01,           '');
         
            % weak detection
%             detector_delay = 0.1;
%             S.addEvent(detector_delay, {'detector'}) % adding detection before laser
            S.addEvent(obj.tauProbe,        {'greenLaser','detector'}, 'weakSignal');  % add greelaser
            S.addEvent(0.005,           '');

            % System Hamiltonian evolution (correlation time)
            S.addEvent(max(obj.weakDetectionDuration),        MW, 'MW');  % add greelaser

            % small delay
            S.addEvent(Experiment.DEFAULT_LAST_DELAY,           '',                         'lastDelay');       % Last delay

            % strong detection
            S.addEvent(obj.detectionDuration, {'greenLaser', 'detector'}, 'StrongMeasurements');                    % Detection

            
            % reference preperation and detection
            S.addEvent(initDuration,        'greenLaser');                                  % Initialization
            
            S.addEvent(0.1,           '');

            S.addEvent(obj.referenceDetectionDuration,...
                                            {'greenLaser', 'detector'});                    % Reference detection
            S.addEvent(1,                   'greenLaser');                                  % 1usec delay to ensure full overlap of ref detection and laser, and to init first repaet (less important), Yachel 27.02.22

             obj.prepareInternal(S)


            % Set parameter, for saving
            obj.mCurrentXAxisParam.value = obj.weakDetectionDuration;
            pairName = 'Weak Signal';
            obj.signalParam.desc = pairName;
            
            obj.isPlotAlternateAvailable = true;
        end
        
        function perform(obj)
            %%% Initialization
            
            % Normalization constants
            a_2 = (obj.M2max + obj.M2min) / 2;
            a_1 = (obj.M1max + obj.M1min) / 2;

            m_2 = obj.M2max - obj.M2min;
            m_1 = obj.M1max - obj.M1min;

            % Devices (+ Tracker)
            pg = getObjByName(PulseGenerator.NAME);
            spcm = getObjByName(Spcm.NAME);
            tracker = getObjByName(Tracker.NAME);
                if isempty(tracker); throwBaseObjException(Tracker.Name); end
            
            % Some magic numbers
            maxLastDelay = Experiment.DEFAULT_LAST_DELAY + max(obj.weakDetectionDuration);
            
            k = 0; %added by rotem 18.4.21
            f1 = []; %added by rotem 18.4.21
            tau_perm = randperm(length(obj.weakDetectionDuration));
%             obj.tau_permutations(obj.currIter,:) = tau_perm;
            for t = tau_perm
                if obj.currIter <= size(obj.signal, 3) && ...
                        sum(obj.signal(:, t, obj.currIter)) ~= 0
                    continue % Wat?
                end
                success = false;
                f1 = [f1, t]; %added by rotem 18.4.21
                k = k + 1; %added by rotem 18.4.21
                obj.param_idx = t;
                
                for trial = 1 : 10
                    if obj.checkEmergencyStop()
                        return;
                    end
                    try
                        pg.changeSequence('MW', 'duration', obj.weakDetectionDuration(t));
                        if obj.constantTime
                            pg.changeSequence('lastDelay', 'duration', maxLastDelay - obj.weakDetectionDuration(t));
                        end
                        
                        data = obj.getRawData(pg, spcm);
                        
                        % added by rotem 18.4.21 %
                        if isa(spcm, 'SpcmTimeTaggerControlledNiDaqEnabled')
                            [sig(1:3), sterr(1:3)] = obj.processData(data(obj.detectionPeriodsPerRepeat*obj.repeats*(k-1)+1:end));%obj.detectionPeriodsPerRepeat*obj.repeats*k));
                        else
                            [sig(1:3), sterr(1:3)] = obj.processData(data);
                        end
                        
%                         if obj.currIter > 2 && t == tau_perm(15)
%                             sig(1) = sig(2)*3;
%                         end

                        if sig(2)/sig(3) > 2
                            disp(sig)
                            ME = MException('SPCMRead:badSignal', ...
                                'Weird value for the measured signal.');
                            throw(ME);
                        end
                        
                        obj.signal(:, t, obj.currIter) = sig;
                        obj.sterr(:, t, obj.currIter) = sterr;

                        % add update for correlation
%                         obj.correlation(:, t, obj.currIter) = corr;
                        % This is the last change (correlation)! 05.05.2025 %%%%%%%%%%%%%
                        
                        success = true;
                        obj.currParamIter = obj.currParamIter + 1;
                        if obj.currParamIter == 1 || mod(obj.currParamIter, 5) == 0 || obj.currParamIter == obj.totalNumberOfParams
                            if obj.currParamIter > obj.totalNumberOfParams
                                '';
                            end
                            sendEventParamIterationDone(obj);
                        end
                        
                        if obj.isTracking
                            if obj.checkEmergencyStop()
                                return;
                            end
                            isTrackingNeeded = tracker.compareReference(...
                                sig(3), sterr(3), ... % 3 for reference
                                Tracker.REFERENCE_TYPE_KCPS, obj.trackThreshhold);
                            if isTrackingNeeded
                                tracker.trackUsing(TrackablePosition.NAME)
                                obj.prepare;    % Before next measurement
                            end
                        end
                        
                        break;
                    catch err
                        err2warning(err);
                        fprintf('Experiment failed at trial %d, attempting again.\n', trial);
                        try
                            % Maybe we need to manually clear the resources
                             if isa(spcm, 'SpcmTimeTaggerControlledNiDaqEnabled')
                                 obj.restartAverageFlag = 1;
                                 spcm.stopExperimentCount(obj.restartAverageFlag);
                                 break;
                             else
                                 spcm.stopExperimentCount;
                             end
                        catch
                            % But maybe we don't, and that's perfectly ok.
                        end
                    end
                end
                if obj.restartAverageFlag
                    break;
                end
                if ~success
                    obj.emergencyStop;
                    return
                end
            end
            % added by rotem 18.4.21 %
            if length(data) == obj.detectionPeriodsPerRepeat*obj.repeats*obj.getTotalNumberOfParams %if true we're proccessing data at the end of the average
                for k = 1:length(obj.weakDetectionDuration)
                    obj.param_idx = f1(k); % workaround to fix varying detection window size
                    [obj.signal(:, f1(k), obj.currIter), obj.sterr(:, f1(k), obj.currIter)] = obj.processData(data(obj.detectionPeriodsPerRepeat*obj.repeats*(k-1)+1:obj.detectionPeriodsPerRepeat*obj.repeats*k));
                
                
                end
            end
            
            % autocorrelation calculation
            rawDataReshaped = (reshape(data, 3, length(data)/3))';
            for k=1:length(obj.weakDetectionDuration)
                cur_index = f1(k);
                cur_data = rawDataReshaped(obj.repeats*(k-1)+1:obj.repeats*k,:);
                cur_multipication = cur_data(:,2).*cur_data(:,1);
                cur_corr = mean(cur_multipication);
                obj.correlation(cur_index,obj.currIter) = cur_corr;

%                 % normalization without using ref signal
%                 curData1Norm = 2.*(cur_data(:,1) - a_1) ./ m_1;
%                 curData2Norm = 2.*(cur_data(:,2) - a_2) ./ m_2;
                
                % normalzition using ref signal
                % normalization: R_norm = (m / tau_m) / (m_ref / t_ref) - (1 - contrast / 2)
                curDataRef = cur_data(:,3);
%                 curData1Norm = 1.*(cur_data(:,1) ./ curDataRef .* (obj.referenceDetectionDuration / obj.tauProbe) - (1-(obj.NormContrast)));
%                 curData2Norm = 1.*(cur_data(:,2) ./ curDataRef .* (obj.referenceDetectionDuration / obj.detectionDuration) - (1-(obj.NormContrast)));

                curData1Norm =(obj.referenceDetectionDuration / obj.tauProbe) .* (cur_data(:,1) ./ curDataRef) - (1-obj.NormContrast/2);
                curData2Norm =(obj.referenceDetectionDuration / obj.detectionDuration) .* (cur_data(:,2) ./ curDataRef) - (1-obj.NormContrast/2);


                cur_multipicationNorm = curData1Norm .* curData2Norm;
                cur_corrNorm = mean(cur_multipicationNorm);
                obj.correlationNorm(cur_index,obj.currIter) = cur_corrNorm;

               
                cur_multipicationNorm = curData1Norm .* curData2Norm;
                cur_corrNorm = mean(cur_multipicationNorm);
                obj.correlationNorm(cur_index,obj.currIter) = cur_corrNorm;



                
            end

            % Saving results in the Experiment parameters
            Sweak = squeeze(obj.signal(1, :, 1:obj.currIter));
            SweakSterr = squeeze(obj.sterr(1, :, 1:obj.currIter));
            S1 = squeeze(obj.signal(2, :, 1:obj.currIter));
            S1sterr = squeeze(obj.sterr(2, :, 1:obj.currIter));
            S2 = squeeze(obj.signal(3, :, 1:obj.currIter));
            S2sterr = squeeze(obj.sterr(3, :, 1:obj.currIter));

            
            


            [weak_value, weak_sterr] = getRatioDistributionValues(obj, Sweak, S2, SweakSterr, S2sterr);
            [value, sterr] = getRatioDistributionValues(obj, S1, S2, S1sterr, S2sterr);
            obj.signalParam.value = weak_value;
            obj.weakValue = weak_value;
            obj.signalParam.sterr = weak_sterr;
            obj.weakSterr = weak_sterr;
            obj.strongValue = value;
            obj.strongSterr = sterr;
        end
        
        function wrapUp(obj)
            % Things that need to happen when the experiment is done; a
            % counterpart for obj.prepare.
            % In the future, it will also analyze results.
            
            obj.wrapUpInternal()
        end
        
        function mean_correlation = Corr(obj)
            colsToKeep = any(obj.correlation ~= 0, 1);   % Logical index of columns that are NOT all zeros
            corr_filtered = obj.correlation(:, colsToKeep); % Keep only those column
            mean_correlation = mean(corr_filtered, 2);
        end

        
        function params = alternateSignal(obj) %#ok<MANU>
            % Returns alternate view ("referenced") of the data, as an
            % ExpParam, if possible. If not, it returns an empty variable.
%             dataParam = [];

            % Returns alternate view of the data.
            % Return a cell array ExpParams. The first cell is dataParam.
            % The second cell is either another dataParam or a cell of
            % three dataParams. The the last cell is a cell of strings
            % which indiciates what are the ExpParams. It is either
            % {'yParam', 'yParam2'} or {'yParam', 'yParam2+'}
            
            if obj.currIter == 0
                params = ExpResultDoubleVector('FL', [], [], 'Normalized', obj.NAME);
                return
            end
            signal_types = ['Weak Signal', 'Signal'];
            dataParam2 = cell(1, length(obj.detectionPeriodsPerRepeat)-2);

%             for i = 1:2
                S1 = squeeze(obj.signal(2, :, 1:obj.currIter));
                S1sterr = squeeze(obj.sterr(2, :, 1:obj.currIter));
                S2 = squeeze(obj.signal(3, :, 1:obj.currIter));
                S2sterr = squeeze(obj.sterr(3, :, 1:obj.currIter));
            
                [value, sterr] = getRatioDistributionValues(obj, S1, S2, S1sterr, S2sterr);
%                 startReadPair = obj.startReadPairs{i};
%                 startFrom = startReadPair(1);
%                 readFrom = startReadPair(2);
                pairName = 'Signal'; %sprintf('%s', signal_types(2));
                dataParam2 = ExpResultDoubleVector('FL', value, sterr, 'Normalized', obj.NAME, pairName);
%             end
            dataParam = obj.signalParam;
            obj.strongValue = value;
            obj.strongSterr = sterr;
            params = {dataParam, dataParam2, {'yParam', 'yParam2'}};
        end
    end
end