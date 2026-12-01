function L = stedLasers()
% stedLasers - switch the setup's green and STED lasers from the alignment
% routines (the LaserGate objects 'Green Laser' and 'STED Laser' of the
% setup json; on / off through their pulse-streamer channels).
%
%   L = stedLasers();
%   L.set('green', true);   L.set('sted', false);   tf = L.isOn('green');
%   L.fresh                 % true = this call created the lasers (see below)
%
% 'sted': only its AOM switch (the pulse-streamer channel that drives the
% STED AOM) goes off and on; the STED laser source itself is not touched.
% 'green': on = switch and source on (LaserGate.isOn), off = its switch off.
%
% If the lab setup is already loaded in this MATLAB (Setup.init / the main
% GUI), its laser objects are used. Otherwise the pulse generator and the
% lasers are created from the setup json, as Setup.init does (L.fresh =
% true). Then the pulse streamer starts with every channel off (also the
% STED laser's), and its other channels stay off until something turns
% them on.
%
% Used by sweepAxis (option greenFirst, on in alignStedBeam): before
% aligning, the green laser must be at the camera centre.

names = struct('green', 'Green Laser', 'sted', 'STED Laser');
if exist('LaserGate', 'class') ~= 8 || exist('getObjByName', 'file') ~= 2
    error('stedLasers:path', ['The lab code (LaserGate, getObjByName) is not on the MATLAB path: ' ...
        'start MATLAB the way the lab GUI is started, or add C:\\lab\\NV_LAB\\src with its subfolders.']);
end
g = getObjByName(names.green);
s = getObjByName(names.sted);
fresh = false;
if isempty(g) || isempty(s)
    json = JsonInfoReader.getJson();
    if isempty(getObjByName(PulseGenerator.NAME))
        PulseGenerator.create(json.pulseGenerator);
    end
    LaserGate.getLasers();
    g = getObjByName(names.green);
    s = getObjByName(names.sted);
    fresh = true;
end
if isempty(g), error('stedLasers:green', 'No laser named "%s" in the setup json.', names.green); end
if isempty(s), error('stedLasers:sted', 'No laser named "%s" in the setup json.', names.sted); end

L = struct();
L.names = names;
L.fresh = fresh;
L.set = @setOn;
L.isOn = @isOn;

    function setOn(which, tf)
        x = gate(which);
        if strcmpi(which, 'sted') && x.isAomSwitchAvail()
            x.aomSwitch.isEnabled = logical(tf);          % the STED AOM only
        else
            x.isOn = logical(tf);
        end
    end

    function tf = isOn(which)
        x = gate(which);
        if strcmpi(which, 'sted') && x.isAomSwitchAvail()
            tf = logical(x.aomSwitch.isEnabled);
        else
            tf = logical(x.isOn);
        end
    end

    function x = gate(which)
        switch lower(which)
            case 'green', x = g;
            case 'sted',  x = s;
            otherwise, error('stedLasers:which', 'Laser ''green'' or ''sted'', not ''%s''.', which);
        end
    end
end
