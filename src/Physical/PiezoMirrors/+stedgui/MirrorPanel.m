classdef MirrorPanel < handle
    % stedgui.MirrorPanel - the "Mirrors" side tab of the STED alignment
    % window: connection, the counters of all mirrors, moving one mirror by
    % hand (arrows, go to, undo), set zero, saved positions.
    %
    % Moves are non-blocking (startMoveTo); the window's timer calls tick()
    % to see them end. Moves larger than confirmAbove steps are asked first.
    % Same files as the old mirror window: log C:\lab\piezoMirrorGuiLog.txt
    % (written by the window), saved positions piezoMirrorSavedPositions.json
    % next to the counters file, position log C:\lab\piezoMirrorPositionLog.csv.

    properties
        confirmAbove = 2000
    end

    properties (SetAccess = private)
        moving = []                     % the mirror moving by hand, [] = none
    end

    properties (Access = private)
        win                             % stedgui.Window
        ui = struct()
        undo                            % containers.Map: mirror -> Nx2 earlier positions
        src                             % what to connect to (json path or struct)
        only                            % groups to connect
        busyRun = false
    end

    methods
        function obj = MirrorPanel(parent, win, src, only)
            obj.win = win;
            obj.src = src;
            obj.only = only;
            obj.undo = containers.Map('KeyType', 'char', 'ValueType', 'any');
            obj.build(parent);
        end

        function connect(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst)
                obj.ui.conn.Text = 'Connecting ...'; drawnow;
                try
                    inst = PiezoMirrors.init(obj.src, obj.only);
                    obj.win.log('Mirrors connected (%s)', inst.source);
                catch err
                    obj.win.log('Mirrors NOT connected: %s', err.message);
                    obj.refresh();
                    obj.ui.conn.Text = ['NOT CONNECTED: ' err.message];
                    return
                end
            else
                obj.offerReconnect(inst);
            end
            obj.refresh();
        end

        function disconnect(obj)
            if obj.busyRun, return; end
            if ~isempty(obj.moving), obj.win.stopMirrors(); end
            PiezoMirrors.close();
            obj.moving = [];
            obj.win.log('Mirrors disconnected');
            obj.refresh();
        end

        function tf = ready(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            tf = ~isempty(inst) && isvalid(inst);
        end

        function refresh(obj)
            % mirror list, connection text, counters
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst)
                obj.ui.mirror.Items = {'-'};
                obj.ui.conn.Text = 'NOT CONNECTED';
                obj.ui.table.Data = cell(0, 4);
            else
                names = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
                prev = obj.ui.mirror.Value;
                obj.ui.mirror.Items = names;
                if any(strcmp(names, prev)), obj.ui.mirror.Value = prev; end
                lines = cellfun(@(c) sprintf('%s (%s): %s', c.nickname, c.serial, ifelse(c.isDummy, 'DUMMY', 'connected')), ...
                    inst.controllers, 'UniformOutput', false);
                obj.ui.conn.Text = strjoin(lines, '   ');
                obj.counters();
            end
            obj.refreshSaved();
            obj.setEnable();
        end

        function counters(obj)
            % the counters table (all mirrors)
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst), return; end
            n = numel(inst.mirrors);
            d = cell(n, 4);
            for k = 1:n
                m = inst.mirrors{k};
                try
                    p = m.getPosition();
                catch
                    p = [NaN NaN];
                end
                mv = '';
                if ~isempty(obj.moving) && obj.moving == m, mv = 'moving'; end
                d(k, :) = {m.name, p(1), p(2), mv};
            end
            % only when something changed: redrawing a table is slow (it
            % made the live camera picture stall once a second)
            if ~isequaln(d, obj.ui.table.Data), obj.ui.table.Data = d; end
        end

        function tick(obj)
            % from the window's timer (not during runs): has a move ended?
            obj.checkMoveDone();
            obj.counters();
        end

        function setBusy(obj, tf)
            % a run is going: no moves by hand
            obj.busyRun = tf;
            obj.setEnable();
        end

        function stopped(obj)
            % STOP was pressed (the window stopped every controller)
            if ~isempty(obj.moving)
                obj.win.log('STOP: %s stopped at %s', obj.moving.name, mat2str(obj.moving.getPosition()));
            end
            obj.moving = [];
            obj.setEnable();
        end

        % ---------------- moves by hand ----------------
        function moveTo(obj, target, pushUndo)
            % the selected mirror to target [x y] steps (NaN keeps that axis)
            if nargin < 3, pushUndo = true; end
            m = obj.current();
            if isempty(m) || obj.busyRun, return; end
            obj.checkMoveDone();
            if ~isempty(obj.moving)
                obj.win.alert('Wait for the current move to end (or press STOP).'); return
            end
            cur = m.getPosition();
            t = double(target(:)');
            t(isnan(t)) = cur(isnan(t));
            t = round(t);
            if isequal(t, cur), return; end
            % the spot on the camera must be this mirror's beam colour
            % (red for STED, green for green); an unclear colour = no check
            if ~obj.win.colourOk(m.group, m.name), return; end
            if max(abs(t - cur)) > obj.confirmAbove
                if ~obj.win.confirm(sprintf('Move %s by %s steps?', m.name, mat2str(t - cur)), 'Large move'), return; end
            end
            try
                m.startMoveTo(t);
            catch err
                obj.win.alert(err.message); return
            end
            if pushUndo, obj.pushUndo(m.name, cur); end
            obj.moving = m;
            obj.win.log('%s: move %s -> %s', m.name, mat2str(cur), mat2str(t));
            obj.counters();
            obj.setEnable();
        end

        function moveBy(obj, d)
            m = obj.current();
            if isempty(m), return; end
            obj.moveTo(m.getPosition() + round(d(:)'));
        end

        function selectMirror(obj, name)
            obj.ui.mirror.Value = name;
            obj.refreshSaved();
        end
    end

    % =====================================================================
    methods (Access = private)
        function build(obj, parent)
            g = uigridlayout(parent, [11 1], 'RowHeight', {34, 24, 128, 26, 26, 112, 26, 26, 22, 90, 54}, ...
                'Padding', [8 8 8 8], 'RowSpacing', 6, 'Scrollable', 'on');
            obj.ui.conn = uilabel(g, 'Text', 'NOT CONNECTED', 'WordWrap', 'on', 'FontColor', [0.4 0.4 0.4]);
            r = uigridlayout(g, [1 2], 'Padding', 0, 'ColumnSpacing', 6);
            obj.ui.connect = uibutton(r, 'Text', 'Connect', 'ButtonPushedFcn', @(~, ~) obj.connect());
            obj.ui.disconnect = uibutton(r, 'Text', 'Disconnect', 'ButtonPushedFcn', @(~, ~) obj.disconnect());
            obj.ui.table = uitable(g, 'ColumnName', {'mirror', 'x', 'y', ''}, 'ColumnWidth', {70, 70, 70, 'auto'}, ...
                'RowName', {}, 'Data', cell(0, 4), 'ColumnEditable', false, ...
                'CellSelectionCallback', @(~, e) obj.onTablePick(e));
            r = uigridlayout(g, [1 3], 'Padding', 0, 'ColumnWidth', {60, '1x', 118}, 'ColumnSpacing', 6);
            uilabel(r, 'Text', 'Mirror');
            obj.ui.mirror = uidropdown(r, 'Items', {'-'}, 'ValueChangedFcn', @(~, ~) obj.refreshSaved());
            obj.ui.beam = uilabel(r, 'Text', '', 'FontColor', [1 1 1], 'FontWeight', 'bold', ...
                'HorizontalAlignment', 'center');
            r = uigridlayout(g, [1 5], 'Padding', 0, 'ColumnWidth', {60, '1x', 44, 44, 50}, 'ColumnSpacing', 4);
            uilabel(r, 'Text', 'Step');
            obj.ui.step = uieditfield(r, 'numeric', 'Value', 100, 'Limits', [1 20000], 'RoundFractionalValues', 'on');
            for v = [10 100 1000]
                uibutton(r, 'Text', num2str(v), 'ButtonPushedFcn', @(~, ~) set(obj.ui.step, 'Value', v));
            end
            pad = uigridlayout(g, [3 3], 'Padding', [40 0 40 0], 'RowSpacing', 4, 'ColumnSpacing', 4);
            obj.ui.up = obj.padButton(pad, 1, 2, char(8593) + " +y", [0 1]);
            obj.ui.left = obj.padButton(pad, 2, 1, char(8592) + " -x", [-1 0]);
            obj.ui.right = obj.padButton(pad, 2, 3, "+x " + char(8594), [1 0]);
            obj.ui.down = obj.padButton(pad, 3, 2, char(8595) + " -y", [0 -1]);
            obj.ui.undoBtn = uibutton(pad, 'Text', 'Undo', 'ButtonPushedFcn', @(~, ~) obj.onUndo(), ...
                'Tooltip', 'Back to where this mirror was before the last move by hand');
            obj.ui.undoBtn.Layout.Row = 2; obj.ui.undoBtn.Layout.Column = 2;
            r = uigridlayout(g, [1 5], 'Padding', 0, 'ColumnWidth', {60, '1x', '1x', 50, 0}, 'ColumnSpacing', 4);
            uilabel(r, 'Text', 'Go to');
            obj.ui.goX = uieditfield(r, 'text', 'Placeholder', 'x');
            obj.ui.goY = uieditfield(r, 'text', 'Placeholder', 'y');
            obj.ui.go = uibutton(r, 'Text', 'Go', 'ButtonPushedFcn', @(~, ~) obj.onGo());
            r = uigridlayout(g, [1 2], 'Padding', 0, 'ColumnSpacing', 6);
            obj.ui.zero = uibutton(r, 'Text', 'Set zero here', 'ButtonPushedFcn', @(~, ~) obj.onSetZero(), ...
                'Tooltip', 'The counters of this mirror become [0 0]. Nothing moves.');
            obj.ui.toLog = uibutton(r, 'Text', 'Positions to log', 'ButtonPushedFcn', @(~, ~) obj.saveAllToLog(), ...
                'Tooltip', 'Writes all counters to C:\lab\piezoMirrorPositionLog.csv');
            uilabel(g, 'Text', 'Saved positions (selected mirror)', 'FontWeight', 'bold');
            obj.ui.saved = uilistbox(g, 'Items', {}, 'ItemsData', {});
            r = uigridlayout(g, [2 3], 'Padding', 0, 'RowSpacing', 4, 'ColumnSpacing', 4);
            obj.ui.savedName = uieditfield(r, 'text', 'Placeholder', 'name (empty = the time)');
            obj.ui.savedName.Layout.Column = [1 3];
            obj.ui.store = uibutton(r, 'Text', 'Save here', 'ButtonPushedFcn', @(~, ~) obj.onStore());
            obj.ui.goSaved = uibutton(r, 'Text', 'Go to', 'ButtonPushedFcn', @(~, ~) obj.onGoSaved());
            obj.ui.delSaved = uibutton(r, 'Text', 'Delete', 'ButtonPushedFcn', @(~, ~) obj.onDeleteSaved());
        end

        function b = padButton(obj, pad, row, col, txt, d)
            b = uibutton(pad, 'Text', txt, 'FontSize', 13, 'ButtonPushedFcn', @(~, ~) obj.moveBy(d * obj.ui.step.Value));
            b.Layout.Row = row; b.Layout.Column = col;
        end

        function setEnable(obj)
            on = obj.ready() && ~obj.busyRun;
            % while a move by hand runs, nothing that starts another move (one
            % move at a time) or saves a position from the middle of it
            free = on && isempty(obj.moving);
            set([obj.ui.up obj.ui.down obj.ui.left obj.ui.right obj.ui.undoBtn obj.ui.go obj.ui.zero obj.ui.goSaved ...
                obj.ui.mirror obj.ui.store], 'Enable', ifelse(free, 'on', 'off'));
            obj.ui.delSaved.Enable = ifelse(on, 'on', 'off');
            obj.ui.disconnect.Enable = ifelse(obj.ready() && ~obj.busyRun, 'on', 'off');
            obj.ui.connect.Enable = ifelse(~obj.busyRun, 'on', 'off');
        end

        function m = current(obj)
            m = [];
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst), return; end
            k = find(cellfun(@(x) strcmp(x.name, obj.ui.mirror.Value), inst.mirrors), 1);
            if ~isempty(k), m = inst.mirrors{k}; end
        end

        function checkMoveDone(obj)
            % (a local copy: the timer's tick can run inside isMoving and
            % finish the same move first)
            m = obj.moving;
            if isempty(m), return; end
            msg = '';
            try
                if ~isvalid(m)
                    % gone: nothing to say
                elseif ~m.isMoving()
                    msg = sprintf('%s: done, at %s', m.name, mat2str(m.getPosition()));
                else
                    return
                end
            catch err
                msg = sprintf('%s: cannot read its state (%s): treated as stopped', m.name, err.message);
            end
            if isempty(obj.moving) || obj.moving ~= m, return; end      % (already finished meanwhile)
            if ~isempty(msg), obj.win.log('%s', msg); end
            obj.moving = [];
            obj.setEnable();
        end

        function offerReconnect(obj, inst)
            % the open connection lacks the sted or green mirrors: offer to
            % reconnect with all. Nothing moves; the counters are kept.
            if isempty(obj.only), return; end
            want = cellstr(obj.only);
            names = cellfun(@(m) char(m.name), inst.mirrors, 'UniformOutput', false);
            groups = cellfun(@(m) char(m.group), inst.mirrors, 'UniformOutput', false);
            missing = want(~cellfun(@(w) any(strcmpi(w, names)) || any(strcmpi(w, groups)), want));
            if isempty(missing)
                obj.win.log('Using the open mirror connection (%s)', inst.source);
                return
            end
            msg = sprintf(['The open mirror connection has %s, but not %s. Reconnect with both? Nothing moves ' ...
                'and the step counters are kept. (No script may be moving the mirrors now.)'], ...
                strjoin(names, ', '), strjoin(missing, ', '));
            if ~obj.win.confirm(msg, 'Reconnect the mirrors')
                obj.win.log('Kept the open connection (no %s)', strjoin(missing, ', '));
                return
            end
            try
                PiezoMirrors.close();
                inst = PiezoMirrors.init(obj.src, [names(:)', missing(:)']);
                obj.win.log('Reconnected (%s)', inst.source);
            catch err
                obj.win.alert(sprintf('Reconnecting failed: %s', err.message));
            end
        end

        function onTablePick(obj, e)
            if isempty(e.Indices), return; end
            d = obj.ui.table.Data;
            obj.selectMirror(d{e.Indices(1), 1});
        end

        function onGo(obj)
            x = str2double(obj.ui.goX.Value); y = str2double(obj.ui.goY.Value);
            if isempty(strtrim(obj.ui.goX.Value)), x = NaN; elseif ~isfinite(x) || x ~= round(x), x = []; end
            if isempty(strtrim(obj.ui.goY.Value)), y = NaN; elseif ~isfinite(y) || y ~= round(y), y = []; end
            if isempty(x) || isempty(y)
                obj.win.alert('Go to: whole numbers (an empty field keeps that axis).'); return
            end
            obj.moveTo([x y]);
        end

        function onUndo(obj)
            m = obj.current(); if isempty(m), return; end
            if ~isKey(obj.undo, m.name) || isempty(obj.undo(m.name))
                obj.win.alert(sprintf('Nothing to undo for %s.', m.name)); return
            end
            st = obj.undo(m.name);
            obj.win.log('%s: undo -> %s', m.name, mat2str(st(end, :)));
            obj.moveTo(st(end, :), false);
            if ~isempty(obj.moving) || isequal(m.getPosition(), st(end, :))
                obj.undo(m.name) = st(1:end - 1, :);
            end
        end

        function pushUndo(obj, name, pos)
            if isKey(obj.undo, name), st = obj.undo(name); else, st = zeros(0, 2); end
            st(end + 1, :) = pos;
            if size(st, 1) > 50, st = st(end - 49:end, :); end
            obj.undo(name) = st;
        end

        function onSetZero(obj)
            m = obj.current(); if isempty(m), return; end
            p = m.getPosition();
            if ~obj.win.confirm(sprintf(['The position %s of %s becomes [0 0]? Nothing moves. Saved positions and ' ...
                    'undo of this mirror refer to the old zero and become shifted.'], mat2str(p), m.name), 'Set zero'), return; end
            w = warning('off', 'PiezoMirror:zero');
            m.setZeroHere();
            warning(w);
            if isKey(obj.undo, m.name), remove(obj.undo, m.name); end
            obj.win.log('%s: zero set here (was %s)', m.name, mat2str(p));
            obj.counters();
        end

        % ---------------- saved positions ----------------
        function f = savedFile(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            d = obj.win.logDir;
            if ~isempty(inst) && ~isempty(inst.positionFile), d = fileparts(inst.positionFile); end
            f = fullfile(d, 'piezoMirrorSavedPositions.json');
        end

        function [s, e, key] = readSaved(obj, name)
            s = struct();
            f = obj.savedFile();
            if isfile(f)
                try, s = jsondecode(fileread(f)); catch err, obj.win.log('Cannot read %s: %s', f, err.message); end
            end
            key = matlab.lang.makeValidName(name);
            e = struct('name', {}, 'x', {}, 'y', {}, 'time', {});
            if isfield(s, key) && ~isempty(s.(key))
                v = s.(key);
                if iscell(v), v = [v{:}]; end
                e = v(:)';
            end
        end

        function writeSaved(obj, s)
            f = obj.savedFile();
            fid = fopen(f, 'w');
            if fid < 0, obj.win.alert(sprintf('Cannot write %s', f)); return; end
            fprintf(fid, '%s', jsonencode(s, 'PrettyPrint', true));
            fclose(fid);
        end

        function showBeam(obj)
            % the selected mirror's beam colour: the Mirror list in that
            % colour, the buttons that move it tinted
            m = obj.current();
            grp = '';
            if ~isempty(m), grp = m.group; end
            [name, word, strong, light] = stedgui.pairColour(grp);
            dd = obj.ui.mirror;
            moveBtns = [obj.ui.up obj.ui.down obj.ui.left obj.ui.right obj.ui.undoBtn obj.ui.go obj.ui.goSaved];
            if isempty(name)
                dd.BackgroundColor = [1 1 1]; dd.FontColor = [0 0 0]; dd.FontWeight = 'normal';
                obj.ui.beam.Text = ''; obj.ui.beam.BackgroundColor = 'none';
                set(moveBtns, 'BackgroundColor', [0.96 0.96 0.96]);
                return
            end
            dd.BackgroundColor = strong; dd.FontColor = [1 1 1]; dd.FontWeight = 'bold';
            obj.ui.beam.Text = sprintf('%s beam', upper(word));
            obj.ui.beam.BackgroundColor = strong;
            obj.ui.beam.Tooltip = sprintf(['%s moves the %s beam. It moves only while the spot on the camera is %s ' ...
                '(no check when the colour is unclear, e.g. the beam off the camera).'], m.name, word, name);
            set(moveBtns, 'BackgroundColor', light);
        end

        function refreshSaved(obj)
            obj.showBeam();
            m = obj.current();
            if isempty(m), obj.ui.saved.Items = {}; obj.ui.saved.ItemsData = {}; return; end
            [~, e] = obj.readSaved(m.name);
            obj.ui.saved.Items = arrayfun(@(r) sprintf('%s   [%d %d]', r.name, r.x, r.y), e, 'UniformOutput', false);
            obj.ui.saved.ItemsData = num2cell(1:numel(e));
        end

        function onStore(obj)
            m = obj.current(); if isempty(m), return; end
            p = m.getPosition();
            t = datestr(now, 'yyyy-mm-dd HH:MM:SS');
            nm = strtrim(obj.ui.savedName.Value);
            if isempty(nm), nm = t; end
            [s, e, key] = obj.readSaved(m.name);
            e(end + 1) = struct('name', nm, 'x', p(1), 'y', p(2), 'time', t);
            s.(key) = e;
            obj.writeSaved(s);
            obj.appendCsv(t, nm, m.name, p);
            obj.ui.savedName.Value = '';
            obj.win.log('%s: stored "%s" = %s', m.name, nm, mat2str(p));
            obj.refreshSaved();
        end

        function onGoSaved(obj)
            m = obj.current(); if isempty(m), return; end
            k = obj.ui.saved.Value;
            if isempty(k), obj.win.alert('Pick a saved position first.'); return; end
            [~, e] = obj.readSaved(m.name);
            obj.win.log('%s: go to saved "%s"', m.name, e(k).name);
            obj.moveTo([e(k).x e(k).y]);
        end

        function onDeleteSaved(obj)
            m = obj.current(); if isempty(m), return; end
            k = obj.ui.saved.Value;
            if isempty(k), return; end
            [s, e, key] = obj.readSaved(m.name);
            if ~obj.win.confirm(sprintf('Delete the saved position "%s" of %s?', e(k).name, m.name), 'Delete'), return; end
            obj.win.log('%s: deleted saved "%s"', m.name, e(k).name);
            e(k) = [];
            s.(key) = e;
            obj.writeSaved(s);
            obj.refreshSaved();
        end

        function saveAllToLog(obj)
            inst = PiezoMirrors.getInstanceIfExists();
            if isempty(inst), return; end
            t = datestr(now, 'yyyy-mm-dd HH:MM:SS');
            for k = 1:numel(inst.mirrors)
                obj.appendCsv(t, 'GUI', inst.mirrors{k}.name, inst.mirrors{k}.getPosition());
            end
            obj.win.log('All counters written to %s', fullfile(obj.win.logDir, 'piezoMirrorPositionLog.csv'));
        end

        function appendCsv(obj, t, label, name, p)
            f = fullfile(obj.win.logDir, 'piezoMirrorPositionLog.csv');
            newFile = ~isfile(f);
            fid = fopen(f, 'a');
            if fid < 0, obj.win.log('Cannot write %s', f); return; end
            if newFile, fprintf(fid, 'time,label,mirror,x_steps,y_steps\n'); end
            fprintf(fid, '%s,%s,%s,%d,%d\n', t, strrep(label, ',', ';'), name, p);
            fclose(fid);
        end
    end
end

function v = ifelse(c, a, b)
if c, v = a; else, v = b; end
end
