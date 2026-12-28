function w = stedGui(varargin)
% stedGui - opens the STED alignment window: the camera, the sweep graphs
% and the piezo mirrors in one window. Everything is run from its buttons.
%
%   stedGui           % opens it (or brings the open one to the front; an
%                     % open one that stopped working - its live picture
%                     % stopped, or it runs older code - is closed and a
%                     % new one opened)
%
% In the window: pick a routine in the bar at the top and press START.
%   Align (x and y rounds)   sted2 walks the beam through the iris, sted1 keeps
%                            the spot on the camera centre, until aligned
%   One axis                 the same on one axis, again while it gets brighter
%   Check (nothing changes)  one look per axis; the mirrors go back
%   Brightness steps         small far-mirror steps towards more light
%   Green onto red           green1 / green2 put the green spot on the red one
%   Centre the spot          the near mirror puts the spot on the camera centre
% STOP (or Esc) stops every mirror at once. The Mirrors tab on the right moves
% a mirror by hand; the Settings tab has every other setting; the Log tab
% says what was done. Runs are saved in C:\lab\piezoMirrorCalibration.
%
% Options for tests (see stedgui.Window): stedGui('camera', cam, 'mirrors',
% cfg, 'lasers', fakeLasers, 'visible', false, 'answers', @f, ...)
% A call with options always opens a new window.

old = findall(groot, 'Type', 'figure', 'Tag', 'stedGui');
if nargin == 0 && ~isempty(old)
    w = old(1).UserData;
    ok = false;
    try, ok = isa(w, 'stedgui.Window') && w.isHealthy(); catch, end   % older code: no isHealthy
    if ok
        figure(old(1));
        if nargout == 0, clear w; end
        return
    end
    fprintf('stedGui: the open window stopped working - closing it and opening a new one.\n');
    closeBroken(old);
end
if exist('ThorlabsCamera', 'class') ~= 8
    addpath(fullfile(fileparts(fileparts(mfilename('fullpath'))), 'Camera'));
end
w = stedgui.Window(varargin{:});
if nargout == 0, clear w; end
end

function closeBroken(figs)
% closes the stedGui windows properly (timer stopped, camera released,
% mirrors left connected), and any timer of theirs left behind
for k = 1:numel(figs)
    w = figs(k).UserData;
    try
        if isa(w, 'stedgui.Window') && isvalid(w), delete(w); end
    catch err
        fprintf('stedGui: closing the old window: %s\n', err.message);
    end
    if isvalid(figs(k)), delete(figs(k)); end
end
t = [timerfind('Name', 'stedGuiTimer'), timerfind('Name', 'stedGuiTimerRestart')];
if ~isempty(t), stop(t); delete(t); end
end
