saveMirrorPositions;
%%

cd C:\lab\NV_LAB\src\Physical\PiezoMirrors
PiezoMirrorGui([], 'sted')

%%
res = alignStedBeam()
%aligned = checkStedAlignment();


%{
%% STED 1 mirror: [ch1 = –X, ch2 = +y]
m = PiezoMirrors.get('sted1');
%m.moveTo([-500 0])
m.moveBy([0 +100])

%% STED 2 mirror: [ch3 = +X, ch4 = +Y]
m = PiezoMirrors.get('sted2');
%m.moveTo([1000 0])

m.moveBy([0 -300])
%}