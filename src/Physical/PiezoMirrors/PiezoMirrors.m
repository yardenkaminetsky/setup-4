classdef PiezoMirrors < handle
    % PiezoMirrors - all PIM1 mirrors of the setup (KIM101 controllers),
    % configured by the "piezoMirrors" section of the setup json.
    %
    %   PiezoMirrors.init                 % from the current setup json (C:\lab\setupInfoLocation.json)
    %   PiezoMirrors.init('X:\path\file.json')  % from a given json (whole setup json or a bare section)
    %   PiezoMirrors.init(file, 'sted')   % only the mirrors of group 'sted' (or names, e.g. {'sted1','green2'});
    %                                     % controllers with no selected mirror are not connected
    %   PiezoMirrors.list                 % table of mirrors and positions
    %   m = PiezoMirrors.get('green1');   % one PiezoMirror
    %   ms = PiezoMirrors.group('sted');  % cell of the mirrors in a group
    %   PiezoMirrors.close                % disconnect everything
    %
    % Open-loop bookkeeping: a KIM101 counter restarts at 0 after a power
    % cycle. After every move the counters are written to "positionFile";
    % at init, a cube that reads all zeros while the file holds non-zero
    % values gets the saved counters back (SetPositionAs, no motion).
    % Counters that disagree with the file are kept and reported.
    %
    % New code for Setup 4 (2026-11-23). Independent of MirrorManager/ClassMirror.

    properties (SetAccess = private)
        controllers = {}        % cell of Kim101Controller
        mirrors = {}            % cell of PiezoMirror
        positionFile = ''       % '' = do not persist
        source = ''             % where the config came from
    end

    methods (Static)
        function obj = init(src, only)
            % (Re)create from the json. Closes an existing instance first.
            % only: group name(s) or mirror name(s) to load; [] = all.
            if nargin < 1, src = []; end
            if nargin < 2, only = []; end
            PiezoMirrors.instance('close');
            obj = PiezoMirrors(src, only);
            PiezoMirrors.instance('set', obj);
        end

        function obj = getInstance()
            obj = PiezoMirrors.instance('get');
            if isempty(obj)
                obj = PiezoMirrors.init();
            end
        end

        function obj = getInstanceIfExists()
            % The current instance, or [] if not initialised (does not connect).
            obj = PiezoMirrors.instance('get');
        end

        function m = get(name)
            obj = PiezoMirrors.getInstance();
            names = cellfun(@(x) x.name, obj.mirrors, 'UniformOutput', false);
            k = find(strcmpi(names, name), 1);
            if isempty(k)
                error('PiezoMirrors:name', 'No mirror "%s". Mirrors: %s', name, strjoin(names, ', '));
            end
            m = obj.mirrors{k};
        end

        function ms = group(g)
            obj = PiezoMirrors.getInstance();
            ms = obj.mirrors(cellfun(@(x) strcmpi(x.group, g), obj.mirrors));
        end

        function t = list()
            obj = PiezoMirrors.getInstance();
            n = numel(obj.mirrors);
            fprintf('\n  %-10s %-7s %-10s %-8s %s\n', 'mirror', 'group', 'KIM101', 'ch[x y]', 'position [x y] steps');
            rows = cell(n, 5);
            for k = 1:n
                m = obj.mirrors{k};
                p = m.getPosition();
                fprintf('  %-10s %-7s %-10s [%d %d]    [%d %d]\n', m.name, m.group, ...
                    m.controller.serial, m.channels, p);
                rows(k,:) = {m.name, m.group, m.controller.serial, m.channels, p};
            end
            fprintf('\n');
            if nargout
                t = cell2struct(rows, {'name','group','controller','channels','position'}, 2);
            end
        end

        function close()
            PiezoMirrors.instance('close');
        end
    end

    methods
        function delete(obj)
            for k = 1:numel(obj.controllers)
                if isvalid(obj.controllers{k}), delete(obj.controllers{k}); end
            end
        end

        function savePositions(obj)
            if isempty(obj.positionFile), return; end
            s = struct('updated', datestr(now, 'yyyy-mm-dd HH:MM:SS'), 'controllers', struct());
            if isfile(obj.positionFile)
                try, s = jsondecode(fileread(obj.positionFile)); s.updated = datestr(now, 'yyyy-mm-dd HH:MM:SS'); catch, end
                if ~isfield(s, 'controllers') || ~isstruct(s.controllers), s.controllers = struct(); end
            end
            for k = 1:numel(obj.controllers)
                c = obj.controllers{k};
                s.controllers.(PiezoMirrors.key(c.serial)) = c.getPosition(1:c.N_CHANNELS);
            end
            fid = fopen(obj.positionFile, 'w');
            if fid < 0
                warning('PiezoMirrors:file', 'Cannot write position file %s.', obj.positionFile);
                return
            end
            fprintf(fid, '%s', jsonencode(s));
            fclose(fid);
        end
    end

    methods (Access = private)
        function obj = PiezoMirrors(src, only)
            cfg = PiezoMirrors.readConfig(src);
            obj.source = cfg.source__;
            [cfg.mirrors, cfg.controllers] = PiezoMirrors.select(cfg.mirrors, cfg.controllers, only);
            if isfield(cfg, 'positionFile') && ~isempty(cfg.positionFile)
                obj.positionFile = char(cfg.positionFile);
            end

            ctrlCfg = PiezoMirrors.asCell(cfg.controllers);
            mirCfg  = PiezoMirrors.asCell(cfg.mirrors);
            nick = cell(1, numel(ctrlCfg));
            try
                for k = 1:numel(ctrlCfg)
                    c = Kim101Controller(ctrlCfg{k});
                    obj.controllers{k} = c;
                    nick{k} = c.nickname;
                end
                if numel(unique(nick)) < numel(nick)
                    error('PiezoMirrors:config', 'Controller nicknames must be unique.');
                end
                obj.restorePositions();

                used = {};
                names = {};
                onMoved = @(m) obj.savePositions();
                for k = 1:numel(mirCfg)
                    mc = mirCfg{k};
                    kc = find(strcmp(nick, char(mc.controller)) | ...
                              strcmp(cellfun(@(c) c.serial, obj.controllers, 'UniformOutput', false), char(mc.controller)), 1);
                    if isempty(kc)
                        error('PiezoMirrors:config', 'Mirror "%s": unknown controller "%s".', mc.name, char(mc.controller));
                    end
                    m = PiezoMirror(mc, obj.controllers{kc}, onMoved);
                    for ch = m.channels
                        tag = sprintf('%s/%d', m.controller.serial, ch);
                        if any(strcmp(used, tag))
                            error('PiezoMirrors:config', 'Channel %d of KIM101 %s is used by two mirrors.', ch, m.controller.serial);
                        end
                        used{end+1} = tag; %#ok<AGROW>
                    end
                    if any(strcmpi(names, m.name))
                        error('PiezoMirrors:config', 'Mirror name "%s" used twice.', m.name);
                    end
                    names{end+1} = m.name; %#ok<AGROW>
                    obj.mirrors{end+1} = m;
                end
            catch err
                obj.delete();
                rethrow(err);
            end
            fprintf('PiezoMirrors: %d mirror(s) on %d KIM101(s) from %s\n', ...
                numel(obj.mirrors), numel(obj.controllers), obj.source);
        end

        function restorePositions(obj)
            if isempty(obj.positionFile) || ~isfile(obj.positionFile), return; end
            try
                s = jsondecode(fileread(obj.positionFile));
            catch err
                warning('PiezoMirrors:file', 'Cannot read %s (%s); counters not restored.', obj.positionFile, err.message);
                return
            end
            if ~isfield(s, 'controllers'), return; end
            for k = 1:numel(obj.controllers)
                c = obj.controllers{k};
                f = PiezoMirrors.key(c.serial);
                if ~isfield(s.controllers, f), continue; end
                saved = double(s.controllers.(f)(:)');
                now_ = c.getPosition(1:c.N_CHANNELS);
                if isequal(now_, saved), continue; end
                if all(now_ == 0)
                    for ch = 1:c.N_CHANNELS
                        c.setPositionAs(ch, saved(ch));
                    end
                    fprintf(['PiezoMirrors: KIM101 %s read all zeros (power cycle?); restored saved counters %s.\n' ...
                             '  Valid only if nothing moved the mirrors since (front-panel jog, Kinesis GUI).\n'], ...
                             c.serial, mat2str(saved));
                else
                    warning('PiezoMirrors:mismatch', ...
                        'KIM101 %s counters %s differ from the saved %s; keeping the controller''s values.', ...
                        c.serial, mat2str(now_), mat2str(saved));
                end
            end
        end
    end

    methods (Static, Access = private)
        function out = instance(action, obj)
            persistent inst
            out = [];
            switch action
                case 'get'
                    if ~isempty(inst) && isvalid(inst), out = inst; end
                case 'set'
                    inst = obj;
                case 'close'
                    if ~isempty(inst) && isvalid(inst), delete(inst); end
                    inst = [];
            end
        end

        function cfg = readConfig(src)
            if isempty(src)
                % The setup's current json, via the framework's location file
                if exist('JsonInfoReader', 'class') ~= 8 && exist('JsonInfoReader', 'file') ~= 2
                    error('PiezoMirrors:json', 'JsonInfoReader not on the path; pass the json file to PiezoMirrors.init.');
                end
                j = JsonInfoReader.getJson();
                where = 'the current setup json';
            elseif ischar(src) || isstring(src)
                j = jsondecode(fileread(char(src)));
                where = char(src);
            elseif isstruct(src)
                j = src;
                where = 'a struct';
            else
                error('PiezoMirrors:json', 'init expects a json path, a struct, or nothing.');
            end
            if isfield(j, 'piezoMirrors')
                cfg = j.piezoMirrors;
            elseif isfield(j, 'controllers') && isfield(j, 'mirrors')
                cfg = j;
            else
                error('PiezoMirrors:json', 'No "piezoMirrors" section in %s.', where);
            end
            if ~isfield(cfg, 'controllers') || ~isfield(cfg, 'mirrors')
                error('PiezoMirrors:json', '"piezoMirrors" needs "controllers" and "mirrors".');
            end
            cfg.source__ = where;
        end

        function [mirs, ctrls] = select(mirs, ctrls, only)
            % Keep the mirrors whose group or name is in `only`, and the
            % controllers those mirrors use.
            mirs = PiezoMirrors.asCell(mirs);
            ctrls = PiezoMirrors.asCell(ctrls);
            if isempty(only), return; end
            only = cellstr(only);
            keep = false(1, numel(mirs));
            for k = 1:numel(mirs)
                g = ''; if isfield(mirs{k}, 'group') && ~isempty(mirs{k}.group), g = char(mirs{k}.group); end
                keep(k) = any(strcmpi(only, char(mirs{k}.name))) || any(strcmpi(only, g));
            end
            if ~any(keep)
                error('PiezoMirrors:select', 'No mirror matches %s.', strjoin(only, ', '));
            end
            mirs = mirs(keep);
            used = cellfun(@(m) char(m.controller), mirs, 'UniformOutput', false);
            keepC = cellfun(@(c) any(strcmp(used, char(c.serial))) || ...
                (isfield(c, 'nickname') && any(strcmp(used, char(c.nickname)))), ctrls);
            ctrls = ctrls(keepC);
        end

        function c = asCell(v)
            if iscell(v), c = v(:)'; else, c = num2cell(v(:)'); end
        end

        function f = key(serial)
            f = ['SN' regexprep(char(serial), '[^A-Za-z0-9_]', '_')];
        end
    end
end
