classdef PiezoMirror < handle
    % PiezoMirror - one PIM1 mirror mount = two channels of a KIM101.
    %
    % Positions are [x y] in KIM101 steps (open loop): the number of
    % piezo-inertia pulses sent, not a measured angle. One step is roughly
    % 0.5 urad of mirror tilt (1 urad of beam deflection) for a 1" PIM1,
    % but the real step varies by >20% and + steps differ from - steps,
    % so going +N then -N does not return the mirror exactly.
    % Optional per-axis, per-direction calibration converts steps to angle
    % (urad of mirror tilt); without it the angle methods refuse to run:
    %   "uradPerStep": [[x+, x-], [y+, y-]]            one value per direction, or
    %   "uradPerStepByMoveSize": {"steps": [50, 100, 200, 500],
    %       "xPlus": [...], "xMinus": [...], "yPlus": [...], "yMinus": [...]}
    % The table wins when both are given: a move of n steps uses the value
    % for n (straight-line interpolation between the listed sizes; the
    % smallest size's value below it, the largest size's value above it).
    %
    %   m.angleForSteps(1, -120)   % urad that a -120 step x move tilts the mirror
    %   m.stepsForAngle(1, 50)     % steps for a +50 urad x tilt
    %   m.moveByAngle([50 0])      % move by +50 urad in x
    %
    %   m = PiezoMirrors.get('green1');
    %   m.getPosition            % [x y] steps
    %   m.moveBy([200 0])        % relative, steps
    %   m.moveTo([1000 -500])    % absolute, steps
    %   m.stepX(-50); m.stepY(20)
    %   m.goHome                 % back to [0 0] (the counter zero)
    %
    % Every move checks the soft limits and the single-move cap from the
    % json, and the new position is written to the position file so it
    % survives a power cycle of the cube (see PiezoMirrors).

    properties (Constant)
        % Thorlabs typical mirror TILT per step for a 1" PIM1 driven by a
        % KIM101 (~20 nm actuator step). The beam deflects by twice this.
        % Real steps vary by more than 20%, and + and - steps differ, so
        % this is only an order of magnitude until the mirror is
        % calibrated ("uradPerStep" in the json).
        NOMINAL_URAD_PER_STEP = 0.5
    end

    properties (SetAccess = private)
        name                    % e.g. 'green1'
        group                   % e.g. 'green' or 'sted'
        description = ''
        controller              % Kim101Controller handle
        channels                % [chX chY], 1..4
        invert = [false false]  % flip the sign of an axis
        limits = []             % 2x2 [xmin xmax; ymin ymax] steps, [] = none
        maxSingleMove = 20000   % refuse a single move larger than this (steps)
        uradPerStep = []        % 2x2 [x+ x-; y+ y-] urad/step, [] = uncalibrated
        stepTable = []          % urad/step by move size: struct N (1xK steps), K (Kx4: x+ x- y+ y-); [] = none
        nominalUradPerStep = [] % set in the constructor: json "nominalUradPerStep", else NOMINAL_URAD_PER_STEP
    end

    properties (Access = private)
        onMoved                 % callback @(mirror) after every move (position file)
        queue = zeros(0, 2)     % non-blocking move: rows [channel rawTarget] still to do
        activeCh = []           % channel currently moving ([] = none)
    end

    methods
        function obj = PiezoMirror(cfg, controller, onMoved)
            obj.name        = char(cfg.name);
            obj.group       = PiezoMirror.field(cfg, 'group', '');
            obj.description = PiezoMirror.field(cfg, 'description', '');
            obj.controller  = controller;
            obj.channels    = double(cfg.channels(:)');
            if numel(obj.channels) ~= 2 || obj.channels(1) == obj.channels(2)
                error('PiezoMirror:config', 'Mirror "%s": "channels" must be two different channels.', obj.name);
            end
            if any(obj.channels ~= round(obj.channels)) || any(obj.channels < 1) || any(obj.channels > controller.N_CHANNELS)
                error('PiezoMirror:config', 'Mirror "%s": channels must be 1..%d (got %s).', ...
                    obj.name, controller.N_CHANNELS, mat2str(obj.channels));
            end
            obj.invert        = logical(PiezoMirror.field(cfg, 'invert', [false false]));
            obj.invert        = obj.invert(:)';
            obj.limits        = PiezoMirror.as2x2(PiezoMirror.field(cfg, 'limits', []), obj.name, 'limits');
            obj.maxSingleMove = PiezoMirror.field(cfg, 'maxSingleMove', 20000);
            obj.uradPerStep   = PiezoMirror.as2x2(PiezoMirror.field(cfg, 'uradPerStep', []), obj.name, 'uradPerStep');
            obj.stepTable     = PiezoMirror.parseTable(PiezoMirror.field(cfg, 'uradPerStepByMoveSize', []), obj.name);
            obj.nominalUradPerStep = double(PiezoMirror.field(cfg, 'nominalUradPerStep', PiezoMirror.NOMINAL_URAD_PER_STEP));
            if nargin >= 3, obj.onMoved = onMoved; end
            if ~isempty(obj.limits) && any(obj.limits(:,1) >= obj.limits(:,2))
                error('PiezoMirror:config', 'Mirror "%s": limits must be [min max] per axis.', obj.name);
            end
        end

        % ---------------- steps ----------------
        function pos = getPosition(obj)
            raw = obj.controller.getPosition(obj.channels);
            pos = raw .* obj.sign();
        end

        function moveTo(obj, target)
            % Absolute move, [x y] steps. NaN keeps that axis where it is.
            target = double(target(:)');
            if numel(target) ~= 2, error('PiezoMirror:arg', 'Target must be [x y].'); end
            cur = obj.getPosition();
            keep = isnan(target);
            target(keep) = cur(keep);
            target = round(target);
            obj.checkMove(cur, target);
            s = obj.sign();
            for ax = 1:2
                if target(ax) ~= cur(ax)
                    obj.controller.moveTo(obj.channels(ax), target(ax) * s(ax));
                end
            end
            obj.notifyMoved();
        end

        function moveBy(obj, delta)
            % Relative move, [dx dy] steps.
            delta = double(delta(:)');
            if numel(delta) ~= 2, error('PiezoMirror:arg', 'Delta must be [dx dy].'); end
            obj.moveTo(obj.getPosition() + round(delta));
        end

        function stepX(obj, n), obj.moveBy([n 0]); end
        function stepY(obj, n), obj.moveBy([0 n]); end
        function goHome(obj),   obj.moveTo([0 0]); end

        % ---------------- non-blocking (for GUIs) ----------------
        function startMoveTo(obj, target)
            % Like moveTo, but returns at once. Same checks (limits, cap).
            % Call isMoving() regularly (e.g. from a timer) until false:
            % it starts the Y axis after X and saves the position file.
            target = double(target(:)');
            if numel(target) ~= 2, error('PiezoMirror:arg', 'Target must be [x y].'); end
            if obj.isMoving()
                error('PiezoMirror:busy', 'Mirror %s is already moving.', obj.name);
            end
            cur = obj.getPosition();
            keep = isnan(target);
            target(keep) = cur(keep);
            target = round(target);
            obj.checkMove(cur, target);
            s = obj.sign();
            q = zeros(0, 2);
            for ax = 1:2
                if target(ax) ~= cur(ax)
                    q(end+1, :) = [obj.channels(ax), target(ax) * s(ax)]; %#ok<AGROW>
                end
            end
            obj.queue = q;
            obj.startNext();
        end

        function startMoveBy(obj, delta)
            delta = double(delta(:)');
            if numel(delta) ~= 2, error('PiezoMirror:arg', 'Delta must be [dx dy].'); end
            obj.startMoveTo(obj.getPosition() + round(delta));
        end

        function tf = isMoving(obj)
            % Advances a non-blocking move; true while it is running.
            if isempty(obj.activeCh), tf = false; return; end
            if obj.controller.isMoving(obj.activeCh)
                tf = true; return
            end
            obj.startNext();
            tf = ~isempty(obj.activeCh);
            if ~tf, obj.notifyMoved(); end
        end

        function stop(obj)
            wasMoving = ~isempty(obj.activeCh);
            obj.queue = zeros(0, 2);
            obj.activeCh = [];
            obj.controller.stop(obj.channels);
            if wasMoving, obj.notifyMoved(); end
        end

        function setZeroHere(obj)
            % Define the current position as [0 0]. DOES NOT MOVE.
            % Soft limits are relative to this zero, so re-check them.
            for ax = 1:2
                obj.controller.setPositionAs(obj.channels(ax), 0);
            end
            obj.notifyMoved();
            if ~isempty(obj.limits)
                warning('PiezoMirror:zero', ...
                    'Mirror %s: zero redefined; the json limits are now relative to this point.', obj.name);
            end
        end

        % ---------------- angle (needs calibration) ----------------
        function tf = isCalibrated(obj)
            tf = ~isempty(obj.stepTable) || ~isempty(obj.uradPerStep);
        end

        function src = calibrationSource(obj)
            % 'table' (by move size), 'ratio' (one value per direction) or 'nominal'
            if ~isempty(obj.stepTable), src = 'table';
            elseif ~isempty(obj.uradPerStep), src = 'ratio';
            else, src = 'nominal';
            end
        end

        function k = uradPerStepAt(obj, ax, dirSign, n)
            % urad of mirror tilt per step for a move of n steps on axis ax
            % (1 = x, 2 = y) in direction dirSign (+1 / -1), from the table,
            % else from uradPerStep, else the nominal value.
            if nargin < 4 || isempty(n), n = []; end
            col = 2 * (ax - 1) + 1 + (dirSign < 0);
            if ~isempty(obj.stepTable)
                K = obj.stepTable.K(:, col);
                ok = isfinite(K);                      % null in the json = not measured / clipped
                N = obj.stepTable.N(ok);
                K = K(ok);
                if isempty(n), n = N(end); end
                n = min(max(abs(n), N(1)), N(end));    % outside the measured sizes: the nearest one
                if isscalar(N), k = K; else, k = interp1(N, K, n, 'linear'); end
            elseif ~isempty(obj.uradPerStep)
                k = obj.uradPerStep(ax, 1 + (dirSign < 0));
            else
                k = obj.nominalUradPerStep;
            end
        end

        function a = angleForSteps(obj, ax, n)
            % Mirror tilt (urad, signed) from a move of n steps (signed) on axis ax.
            if n == 0, a = 0; return; end
            a = sign(n) * abs(n) * obj.uradPerStepAt(ax, sign(n), abs(n));
        end

        function n = stepsForAngle(obj, ax, a)
            % Steps (signed integer) that tilt axis ax by a urad: the
            % inverse of angleForSteps, so it also follows the table.
            if a == 0, n = 0; return; end
            s = sign(a);
            want = abs(a);
            tilt = @(m) m * obj.uradPerStepAt(ax, s, m);
            hi = 1;
            while tilt(hi) < want
                hi = 2 * hi;
                if hi > 1e8, error('PiezoMirror:angle', 'Angle %g urad is out of range.', a); end
            end
            lo = 0;
            while hi - lo > 1                    % tilt(m) increases with m (checked when the table is read)
                mid = floor((lo + hi) / 2);
                if tilt(mid) < want, lo = mid; else, hi = mid; end
            end
            if abs(tilt(lo) - want) <= abs(tilt(hi) - want), n = lo; else, n = hi; end
            n = s * n;
        end

        function [k, calibrated] = stepScale(obj, n)
            % Mirror tilt per step, 2x2 [x+ x-; y+ y-] urad/step, for moves
            % of n steps (default: the largest table size). calibrated =
            % false means these are the nominal values. For display.
            if nargin < 2, n = []; end
            calibrated = obj.isCalibrated();
            k = [obj.uradPerStepAt(1, 1, n), obj.uradPerStepAt(1, -1, n); ...
                 obj.uradPerStepAt(2, 1, n), obj.uradPerStepAt(2, -1, n)];
        end

        function steps = moveByAngle(obj, dUrad)
            % Relative move in urad, [dx dy], using the calibration
            % (table or per-direction values). Returns the steps sent.
            if ~obj.isCalibrated()
                error('PiezoMirror:uncalibrated', ...
                    'Mirror %s has no calibration in the json; use moveBy (steps).', obj.name);
            end
            dUrad = double(dUrad(:)');
            steps = [obj.stepsForAngle(1, dUrad(1)), obj.stepsForAngle(2, dUrad(2))];
            obj.moveBy(steps);
        end

        function s = info(obj)
            s = struct('name', obj.name, 'group', obj.group, ...
                'controller', obj.controller.serial, 'channels', obj.channels, ...
                'position', obj.getPosition(), 'limits', obj.limits);
        end

        function disp(obj)
            if ~isvalid(obj), fprintf('  deleted PiezoMirror\n'); return; end
            try, p = obj.getPosition(); ptxt = sprintf('[%d %d]', p); catch, ptxt = '(unreadable)'; end
            fprintf('  PiezoMirror "%s" (%s): KIM101 %s ch [%d %d], position %s steps\n', ...
                obj.name, obj.group, obj.controller.serial, obj.channels, ptxt);
        end
    end

    methods (Access = private)
        function s = sign(obj)
            s = 1 - 2 * double(obj.invert);
        end

        function checkMove(obj, cur, target)
            d = abs(target - cur);
            if any(d > obj.maxSingleMove)
                error('PiezoMirror:bigMove', ...
                    'Mirror %s: move of %s steps exceeds maxSingleMove = %d. Split it or raise the cap in the json.', ...
                    obj.name, mat2str(target - cur), obj.maxSingleMove);
            end
            if ~isempty(obj.limits)
                ax = 'xy';
                for k = 1:2
                    if target(k) < obj.limits(k,1) || target(k) > obj.limits(k,2)
                        error('PiezoMirror:limit', ...
                            'Mirror %s: %s target %d outside the soft limits [%d %d].', ...
                            obj.name, ax(k), target(k), obj.limits(k,1), obj.limits(k,2));
                    end
                end
            end
        end

        function startNext(obj)
            obj.activeCh = [];
            while ~isempty(obj.queue)
                ch = obj.queue(1, 1); raw = obj.queue(1, 2);
                obj.queue(1, :) = [];
                obj.controller.startMoveTo(ch, raw);
                if obj.controller.isMoving(ch)
                    obj.activeCh = ch;
                    return
                end
            end
        end

        function notifyMoved(obj)
            if ~isempty(obj.onMoved)
                obj.onMoved(obj);
            end
        end
    end

    methods (Static, Access = private)
        function v = field(s, name, default)
            if isfield(s, name) && ~isempty(s.(name)), v = s.(name); else, v = default; end
        end
        function t = parseTable(v, mirrorName)
            % json "uradPerStepByMoveSize" -> struct N (1xK), K (Kx4: x+ x- y+ y-).
            % One value per step size in every list; null (NaN) = not
            % measured or clipped on that axis: that column uses its other
            % sizes (the nearest one outside them).
            t = [];
            if isempty(v), return; end
            need = {'steps', 'xPlus', 'xMinus', 'yPlus', 'yMinus'};
            if ~isstruct(v) || ~all(isfield(v, need))
                error('PiezoMirror:config', ['Mirror "%s": "uradPerStepByMoveSize" needs "steps", ' ...
                    '"xPlus", "xMinus", "yPlus", "yMinus".'], mirrorName);
            end
            N = double(v.steps(:)');
            K = [PiezoMirror.num(v.xPlus), PiezoMirror.num(v.xMinus), PiezoMirror.num(v.yPlus), PiezoMirror.num(v.yMinus)];
            okK = isfinite(K);
            if isempty(N) || size(K, 1) ~= numel(N) || any(diff(N) <= 0) || any(N <= 0) || any(K(okK) <= 0) || ~all(any(okK, 1))
                error('PiezoMirror:config', ['Mirror "%s": "uradPerStepByMoveSize": "steps" must be increasing ' ...
                    'and every list must have one value per step size (positive, or null), at least one ' ...
                    'of them a number.'], mirrorName);
            end
            % the tilt of a move must grow with its size, or the steps for an angle are ambiguous
            for c = 1:4
                Nc = N(okK(:, c));
                if numel(Nc) > 1
                    n = Nc(1):Nc(end);
                    tilt = n .* interp1(Nc, K(okK(:, c), c)', n, 'linear');
                    if any(diff(tilt) <= 0)
                        error('PiezoMirror:config', ['Mirror "%s": "uradPerStepByMoveSize" column %d makes a ' ...
                            'bigger move tilt less than a smaller one.'], mirrorName, c);
                    end
                end
            end
            t = struct('N', N, 'K', K);
        end

        function x = num(v)
            % a json list of numbers and nulls -> column of doubles, null -> NaN
            if iscell(v)
                x = cellfun(@(e) PiezoMirror.pick(isempty(e), NaN, double(e)), v(:));
            else
                x = double(v(:));
            end
        end

        function v = pick(c, a, b)
            if c, v = a; else, v = b; end
        end

        function m = as2x2(v, mirrorName, what)
            if isempty(v), m = []; return; end
            if iscell(v), v = cell2mat(cellfun(@(r) double(r(:)'), v(:), 'UniformOutput', false)); end
            m = double(v);
            if ~isequal(size(m), [2 2])
                error('PiezoMirror:config', 'Mirror "%s": "%s" must be [[a,b],[c,d]].', mirrorName, what);
            end
        end
    end
end
