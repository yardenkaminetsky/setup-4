classdef ExpT1pi < Experiment
    % EXPT1PI  π-prepared T1 Experiment
    % Sequence:
    % Laser init → MW π → dark delay τ → detection → reference
    
    properties (Constant)
        NAME = 'T1_pi';
    end
    
    properties
        frequency       % MHz
        amplitude       % dBm
        tau             % dark delay (us), swept
        piTime          % MW π pulse duration (us), fixed
        nChannels
        constantTime
        tau_permutations
    end
    
    %%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
    methods
        function obj = ExpT1pi(MWChannel)
            obj@Experiment(ExpT1pi.NAME);
            obj.parameterName = 'T1_delay';
            
            % MW channel handling
            if exist('MWChannel', 'var')
                sg = getObjByName(SignalGenerator.NAME);
                if ~iscell(MWChannel)
                    MWChannel = {MWChannel};
                end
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
            
            % Defaults
            obj.repeats   = 10000;
            obj.averages  = 1000;
            obj.nChannels = 1;
            
            obj.frequency = 3029;        % MHz
            obj.amplitude = -10;         % dBm
            obj.piTime    = 0.05;        % us (π pulse)
            obj.tau       =  0.1:40:2000;  % us (dark decay)
            
            obj.constantTime = false;
            obj.tau_permutations = zeros(obj.averages, length(obj.tau));
            
            % Detection / laser timing
            obj.detectionDuration            = 0.25; % us
            obj.referenceDetectionDuration   = 5;    % us
            obj.laserInitializationDuration  = 10;   % us
            
            % Results
            obj.mCurrentXAxisParam = ExpParamDoubleVector( ...
                'T1 delay', [], [], StringHelper.MICROSEC, obj.NAME);
            obj.signalParam = ExpResultDoubleVector( ...
                'FL', [], [], 'Normalized', obj.NAME);
        end
    end
    %% Setters
    methods
        function set.frequency(obj, val)
            checkFrequencyVector(obj, val)
            obj.frequency = val;
            obj.changeFlag = true;
        end
        
        function set.amplitude(obj, val)
            checkFrequencyVector(obj, val)
            obj.amplitude = val;
            obj.changeFlag = true;
        end
        
        function set.tau(obj, val)
            checkTimeVector(obj, val)
            obj.tau = val;
            obj.changeFlag = true;
        end
        
        function set.piTime(obj, val)
            checkTimeScalar(obj, val)
            obj.piTime = val;
            obj.changeFlag = true;
        end
        
        function set.constantTime(obj, val)
            checkBoolean(obj, val)
            obj.constantTime = val;
            obj.changeFlag = true;
        end
    end
    
    %% Experiment interface
    methods
        function [n, list] = getTotalNumberOfParams(obj)
            n = length(obj.tau);
            list = obj.tau;
        end
        
        function changeSequence(obj, idx)
            pg = getObjByName(PulseGenerator.NAME);
            
            % Fixed π pulse
            pg.changeSequence('MW', 'duration', obj.piTime);
            
            % Swept dark delay
            pg.changeSequence('darkDelay', 'duration', obj.tau(idx));
            
            if obj.constantTime
                maxDelay = Experiment.DEFAULT_LAST_DELAY + max(obj.tau);
                pg.changeSequence('lastDelay', ...
                    'duration', maxDelay - obj.tau(idx));
            end
        end
    end
    
    %% Core execution
    methods (Access = protected)
        function prepare(obj)
            initDur = obj.laserInitializationDuration - obj.detectionDuration;
            obj.detectionPeriodsPerRepeat = 2;
            obj.runsPerPerform = 1;
            
            checkDetectionDuration(obj, obj.detectionDuration);
            
            MW = obj.MWChannel;
            S = Sequence;
            
            S.addEvent(obj.smallDelay, '');
            S.addEvent(obj.piTime, MW, 'MW');           % π pulse
            S.addEvent(max(obj.tau), '', 'darkDelay');  % dark decay τ
            S.addEvent(Experiment.DEFAULT_LAST_DELAY, '', 'lastDelay');
            
            % Detection
            S.addEvent(obj.detectionDuration, ...
                {'greenLaser','detector'});
            S.addEvent(initDur, 'greenLaser');
            
            % Reference
            S.addEvent(obj.referenceDetectionDuration, ...
                {'greenLaser','detector'});
            S.addEvent(1, 'greenLaser');
            
            obj.prepareInternal(S);
            obj.mCurrentXAxisParam.value = obj.tau;
        end
        
        function perform(obj)
            if obj.currIter == 1
                obj.tau_permutations = zeros(obj.averages, length(obj.tau));
            end
            
            pg   = getObjByName(PulseGenerator.NAME);
            spcm = getObjByName(Spcm.NAME);
            tracker = getObjByName(Tracker.NAME);
            if isempty(tracker); throwBaseObjException(Tracker.Name); end
            
            tau_perm = randperm(length(obj.tau));
            obj.tau_permutations(obj.currIter,:) = tau_perm;
            
            for k = 1:length(tau_perm)
                t = tau_perm(k);
                obj.changeSequence(t);
                data = obj.getRawData(pg, spcm);
                
                [sig, sterr] = obj.processData(data);
                obj.signal(:,t,obj.currIter) = sig;
                obj.sterr(:,t,obj.currIter)  = sterr;
                
                obj.currParamIter = obj.currParamIter + 1;
                sendEventParamIterationDone(obj);
                
                if obj.isTracking
                    if tracker.compareReference( ...
                            sig(2), sterr(2), ...
                            Tracker.REFERENCE_TYPE_KCPS, obj.trackThreshhold)
                        tracker.trackUsing(TrackablePosition.NAME);
                        obj.prepare;
                    end
                end
            end
            
            % Save normalized signal
            S1 = squeeze(obj.signal(1,:,1:obj.currIter));
            S2 = squeeze(obj.signal(2,:,1:obj.currIter));
            S1e = squeeze(obj.sterr(1,:,1:obj.currIter));
            S2e = squeeze(obj.sterr(2,:,1:obj.currIter));
            
            [val, err] = getRatioDistributionValues(obj, S1, S2, S1e, S2e);
            obj.signalParam.value = val;
            obj.signalParam.sterr = err;
        end
        
        function wrapUp(obj)
            obj.wrapUpInternal();
        end
        function dataParam = alternateSignal(obj) %#ok<MANU>
            % Returns alternate view ("referenced") of the data, as an
            % ExpParam, if possible. If not, it returns an empty variable.
            dataParam = [];
        end
    end
end
