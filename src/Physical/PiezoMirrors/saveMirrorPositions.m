function rec = saveMirrorPositions(label, only, jsonFile)
% saveMirrorPositions - read the current mirror positions and save them.
% NOTHING MOVES.
%
%   saveMirrorPositions                      % STED mirrors, no label
%   saveMirrorPositions('before bead scan')  % with a label
%   saveMirrorPositions('x', 'green')        % other group ('all' = every mirror)
%
% Each call:
%   - prints the positions (KIM101 steps);
%   - appends one line per mirror to C:\lab\piezoMirrorPositionLog.csv
%     (time, label, mirror, x, y);
%   - returns them as a struct array.
%
% It connects only if the mirrors are not connected yet, and leaves the
% connection open for the next commands.
%
% To go back to a saved position later (counter only, see note):
%   m = PiezoMirrors.get('sted1'); m.moveTo([x y])
% The counter is open loop: confirm on the bead scan that the beam is back.

if nargin < 1 || isempty(label), label = ''; end
if nargin < 2 || isempty(only), only = 'sted'; end
if nargin < 3 || isempty(jsonFile)
    jsonFile = 'G:\My Drive\NV Lab\Control code\Lab json\Setup 4\setupInfoNiDaq_noPDL_mirrors.json';
end
logFile = 'C:\lab\piezoMirrorPositionLog.csv';
if isstruct(jsonFile) && isfield(jsonFile, 'logFile__')   % used by the offline test
    logFile = jsonFile.logFile__;
end

% ---- connect only if needed (and only to the wanted mirrors)
inst = [];
try, inst = PiezoMirrors.getInstanceIfExists(); catch, end
if strcmpi(only, 'all'), want = []; else, want = only; end
needInit = isempty(inst);
if ~needInit && ~isempty(want)
    have = cellfun(@(m) m.name, inst.mirrors, 'UniformOutput', false);
    grp  = cellfun(@(m) m.group, inst.mirrors, 'UniformOutput', false);
    w = cellstr(want);
    needInit = ~all(cellfun(@(s) any(strcmpi(have, s)) || any(strcmpi(grp, s)), w));
end
if needInit
    inst = PiezoMirrors.init(jsonFile, want);
end

% ---- read
mirrors = inst.mirrors;
if ~isempty(want)
    w = cellstr(want);
    pick = cellfun(@(m) any(strcmpi(w, m.name)) || any(strcmpi(w, m.group)), mirrors);
    mirrors = mirrors(pick);
end
t = datestr(now, 'yyyy-mm-dd HH:MM:SS');
rec = struct('time', {}, 'label', {}, 'mirror', {}, 'position', {});
fprintf('\n  %s  %s\n', t, label);
for k = 1:numel(mirrors)
    p = mirrors{k}.getPosition();
    fprintf('  %-8s x = %7d   y = %7d   steps\n', mirrors{k}.name, p(1), p(2));
    rec(end+1) = struct('time', t, 'label', label, 'mirror', mirrors{k}.name, 'position', p); %#ok<AGROW>
end
fprintf('\n');

% ---- save (append to the log)
newFile = ~isfile(logFile);
fid = fopen(logFile, 'a');
if fid < 0
    warning('saveMirrorPositions:file', 'Cannot write %s. Positions were only printed.', logFile);
    return
end
if newFile, fprintf(fid, 'time,label,mirror,x_steps,y_steps\n'); end
safeLabel = strrep(label, ',', ';');
for k = 1:numel(rec)
    fprintf(fid, '%s,%s,%s,%d,%d\n', rec(k).time, safeLabel, rec(k).mirror, rec(k).position);
end
fclose(fid);
fprintf('  saved to %s\n', logFile);
end
