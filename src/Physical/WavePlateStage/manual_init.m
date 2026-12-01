% goal: reduce console time to get max or in power (optical attenuator)
mgr = ElliptecManager()

% how to add each mirror
mgr.addDevice('COM6','1')
%mgr.addDevice('COM6','2')
mgr.addDevice('COM8','2')

% get current angle
mgr.getAngle('COM6','1') % infront of GT
%mgr.getAngle('COM6','2') % infront of PBS
mgr.getAngle('COM8','2') % infront of PBS


% % set max power
% mgr.moveToAngle('COM6','1',40.5) % GT
% pause(0.5)
% mgr.moveToAngle('COM6','2',15.5) % PBS
% pause(0.5)


% set min power
mgr.moveToAngle('COM6','1',92.5) % GT
pause(0.5)
% mgr.moveToAngle('COM6','2',60.5) % PBS
% pause(0.5)
mgr.moveToAngle('COM8','2',231.8) % PBS
pause(0.5)
%% Set power
mgr.moveToAngle('COM6','1',25) % GT max@47.5deg
pause(0.5)
% mgr.moveToAngle('COM6','2',59.5) % PBS max@15.5deg
pause(0.5)

% %% get current angle
GT_ang = mgr.getAngle('COM6','1');
disp(sprintf("Lambda/2 infornt of GT: %.2f degrees",GT_ang));

% PBS_ang = mgr.getAngle('COM6','2');
disp(sprintf("Lambda/2 infornt of PBS: %.2f degrees",PBS_ang));



% 12 - minimum of order 1 of slm
% 57 - maximum of order 1 of slm
