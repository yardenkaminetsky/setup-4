classdef NewStripScanResult < handle
    % Independent result windows. Classic MATLAB controls/styles match the main
    % image GUI; the singleton ImageScanResult is deliberately never replaced.
    properties (SetAccess = private)
        Figure
        Axes
        Plan
        Data
        Layer = 1
        Run = []
        Channel = 1
    end
    properties (Access = private)
        PlotHandle = []
        CrossX
        CrossY
        Pin
        Pinned = []
        PinLabel
        HoverLabel
        StatusLabel
        PositionLabel
        LayerLabel
        LayerSlider
        Follow
        Map
        Auto
        Min
        Max
        Style
        CursorGroup
        StopButton
        ApplyRegion
        DragStart = []
        Selection
        PositionTimer = []
        MoveRun = []
        LastMeasured = 0
        Constructed = false
        ChannelControl
        LastStatus = ''
        DataRange
        LastMap = []
        LastCrosshair = []
    end
    methods
        function obj = NewStripScanResult(plan, applyRegion, visibility)
            if nargin < 3; visibility = 'on'; end
            obj.Plan = plan;
            obj.Data = nan([plan.Shape plan.ChannelCount]);
            obj.DataRange = repmat([Inf -Inf],plan.ChannelCount + double(plan.ChannelCount == 2),1);
            obj.ApplyRegion = applyRegion;
            windowName = ['new - Strip scan result ' datestr(now, 'HH:MM:SS.FFF') ' - ' plan.IntensityLabel];
            obj.Figure = figure('Name', windowName, ...
                'NumberTitle', 'off', 'Tag', 'NV_LAB_newStripScanResult', ...
                'Position', [220 100 1000 730], 'Color', get(groot, 'DefaultUicontrolBackgroundColor'), ...
                'Visible', visibility, 'MenuBar', 'none', 'ToolBar', 'none', ...
                'CloseRequestFcn', @(~,~) obj.close());
            construction = onCleanup(@() obj.abortConstruction());
            setappdata(obj.Figure, 'NewStripScanResult', obj);
            popupStyle = GuiComponent.PROP_POPUP;
            buttonStyle = GuiComponent.PROP_BUTTON;
            checkboxStyle = GuiComponent.PROP_CHECKBOX;
            labelStyle = GuiComponent.PROP_LABEL;
            editStyle = GuiComponent.PROP_EDIT;
            radioStyle = GuiComponent.PROP_RADIO;
            stopStyle = GuiComponent.PROP_BUTTON_BIG_RED;
            textStyle = GuiComponent.PROP_TEXT_UNITS;
            sliderStyle = GuiComponent.PROP_SLIDER;
            header = uipanel('Parent', obj.Figure, 'Title', 'Image Options', ...
                'Units', 'normalized', 'Position', [0.01 0.78 0.98 0.21]);
            plotPanel = uipanel('Parent', header, 'Title', 'Plot Options', 'Position', [0.01 0.06 0.18 0.91]);
            styles = ImageScanResult.PLOT_STYLE_OPTIONS_2D;
            if numel(plan.Axes) == 1; styles = ImageScanResult.PLOT_STYLE_OPTIONS_1D; end
            obj.Style = uicontrol(popupStyle{:}, 'Parent', plotPanel, ...
                'Units', 'normalized', 'Position', [0.07 0.66 0.86 0.25], 'String', styles, ...
                'Value', min(2, numel(styles)), 'Callback', @(~,~) obj.setStyle());
            uicontrol(buttonStyle{:}, 'Parent', plotPanel, 'String', 'Figure', ...
                'Units', 'normalized', 'Position', [0.07 0.36 0.86 0.25], ...
                'Callback', @(~,~) AxesHelper.copyToNewFigure(obj.Axes, true));
            uicontrol(buttonStyle{:}, 'Parent', plotPanel, 'String', 'Save data', ...
                'Units', 'normalized', 'Position', [0.07 0.06 0.86 0.25], 'Callback', @(~,~) obj.saveData());
            colors = uipanel('Parent', header, 'Title', 'Colormap', 'Position', [0.20 0.06 0.29 0.91]);
            obj.Map = uicontrol(popupStyle{:}, 'Parent', colors, 'Units', 'normalized', ...
                'Position', [0.03 0.65 0.59 0.28], 'String', ImageScanResult.COLORMAP_OPTIONS, ...
                'Value', 2, 'Callback', @(~,~) obj.colorScale());
            obj.Auto = uicontrol(checkboxStyle{:}, 'Parent', colors, 'Units', 'normalized', ...
                'Position', [0.65 0.65 0.32 0.28], 'String', 'Auto', 'Value', true, 'Callback', @(~,~) obj.colorScale());
            uicontrol(labelStyle{:}, 'Parent', colors, 'Units', 'normalized', ...
                'Position', [0.03 0.29 0.18 0.26], 'String', 'Min');
            obj.Min = uicontrol(editStyle{:}, 'Parent', colors, 'Units', 'normalized', ...
                'Position', [0.23 0.29 0.25 0.26], 'String', '0', 'Callback', @(~,~) obj.manualScale());
            uicontrol(labelStyle{:}, 'Parent', colors, 'Units', 'normalized', ...
                'Position', [0.51 0.29 0.18 0.26], 'String', 'Max');
            obj.Max = uicontrol(editStyle{:}, 'Parent', colors, 'Units', 'normalized', ...
                'Position', [0.71 0.29 0.25 0.26], 'String', '1', 'Callback', @(~,~) obj.manualScale());
            obj.CursorGroup = uibuttongroup('Parent', header, 'Title', 'Cursor', ...
                'Position', [0.50 0.06 0.15 0.91]);
            labels = {'Marker', 'Zoom', 'Move to'};
            for k = 1:3
                uicontrol(radioStyle{:}, 'Parent', obj.CursorGroup, ...
                    'Units', 'normalized', 'Position', [0.08 0.74-(k-1)*0.30 0.90 0.22], ...
                    'String', labels{k}, 'Tag', labels{k});
            end
            info = uipanel('Parent', header, 'Title', 'Scan', 'Position', [0.66 0.06 0.33 0.91]);
            obj.StopButton = uicontrol(stopStyle{:}, 'Parent', info, ...
                'Units', 'normalized', 'Position', [0.04 0.69 0.92 0.23], 'String', 'Stop Scan', ...
                'TooltipString','Stop acquisition and return to the measured scan-start position; HALT cancels motion', ...
                'Callback', @(~,~) obj.stop(true));
            choices = plan.ChannelNames;
            if plan.ChannelCount == 2; choices{end+1} = 'Sum'; end
            obj.ChannelControl = uicontrol(popupStyle{:}, 'Parent', info, ...
                'Units', 'normalized', 'Position', [0.04 0.43 0.92 0.22], ...
                'String', choices, 'Callback', @(~,~) obj.selectChannel(obj.ChannelControl.Value));
            uicontrol(textStyle{:}, 'Parent', info, 'Units', 'normalized', ...
                'Position', [0.04 0.02 0.92 0.38], 'String', sprintf('%s\nREAL motion | Integration %g ms', ...
                plan.IntensityLabel, plan.IntegrationMs));

            plotContainer = uipanel('Parent', obj.Figure, 'BorderType', 'none', ...
                'Position', [0.01 0.23 0.98 0.54]);
            obj.Axes = axes('Parent', plotContainer, 'Position', [0.08 0.12 0.84 0.80], 'Box', 'on');
            names = 'XYZ';
            x = plan.Vectors{plan.Axes(1)};
            if numel(plan.Axes) == 1
                AxesHelper.fill(obj.Axes, obj.displayData(), 1, x, [], sprintf('%s (um)', names(plan.Axes(1))), plan.IntensityLabel);
                obj.PlotHandle = findobj(obj.Axes, 'Type', 'line');
                if isempty(obj.PlotHandle)
                    obj.PlotHandle = plot(obj.Axes, x, nan(size(x)), '-o');
                end
                set(obj.PlotHandle, 'Marker', 'o', 'MarkerSize', 4);
                obj.Axes.XLim = [x(1) x(end)];
            else
                y = plan.Vectors{plan.Axes(2)};
                AxesHelper.fill(obj.Axes, obj.Data(:,:,1), 2, x, y, ...
                    sprintf('%s (um)', names(plan.Axes(1))), sprintf('%s (um)', names(plan.Axes(2))), [], 'SIMULATED a.u.');
                obj.PlotHandle = findobj(obj.Axes, 'Type', 'image');
                if isempty(obj.PlotHandle)
                    obj.PlotHandle = imagesc(obj.Axes, x, y, obj.Data(:,:,1));
                end
                obj.PlotHandle.AlphaDataMapping = 'none';
                obj.PlotHandle.AlphaData = zeros(size(obj.Data(:,:,1)));
                axis(obj.Axes, 'xy');
                cb = colorbar(obj.Axes);
                cb.Label.String = plan.IntensityLabel;
            end
            % AxesHelper skips an entirely NaN array: set labels after its fill.
            xlabel(obj.Axes, sprintf('%s (um)', names(plan.Axes(1))));
            if numel(plan.Axes) == 1
                ylabel(obj.Axes, plan.IntensityLabel);
            else
                ylabel(obj.Axes, sprintf('%s (um)', names(plan.Axes(2))));
            end
            obj.Axes.NextPlot = 'add';
            obj.CrossX = line(obj.Axes, [NaN NaN], [NaN NaN], 'Color', 'k', 'LineStyle', '--');
            obj.CrossY = line(obj.Axes, [NaN NaN], [NaN NaN], 'Color', 'k', 'LineStyle', '--');
            obj.Pin = line(obj.Axes, NaN, NaN, 'Marker', '+', 'Color', 'r', 'MarkerSize', 12, 'LineWidth', 1.5);
            obj.Selection = line(obj.Axes, NaN, NaN, 'Color', 'b', 'LineStyle', '--');
            set([obj.CrossX obj.CrossY obj.Pin obj.Selection], 'HitTest', 'off', 'PickableParts', 'none');
            set([obj.CrossX obj.CrossY obj.Pin obj.Selection], 'XLimInclude', 'off', 'YLimInclude', 'off');
            obj.Figure.WindowButtonMotionFcn = @(~,~) obj.hover();
            obj.Figure.WindowButtonDownFcn = @(~,~) obj.click();
            obj.Figure.WindowButtonUpFcn = @(~,~) obj.endRegion();
            obj.Figure.KeyPressFcn = @(~,event) obj.key(event);
            obj.StatusLabel = obj.label([0.02 0.01 0.96 0.035], ['Ready - ' plan.IntensityLabel '; real stage motion']);
            obj.HoverLabel = obj.label([0.02 0.06 0.96 0.035], 'Hover over a point/pixel for coordinates and intensity');
            obj.PinLabel = obj.label([0.02 0.10 0.96 0.035], 'Marker: click to pin a point');
            obj.PositionLabel = obj.label([0.02 0.14 0.96 0.035], 'Stage: position not available');
            obj.LayerLabel = obj.label([0.02 0.19 0.29 0.035], '');
            obj.LayerSlider = uicontrol(sliderStyle{:}, 'Parent', obj.Figure, ...
                'Units', 'normalized', 'Position', [0.31 0.19 0.47 0.03], ...
                'Min', 1, 'Max', max(2, plan.Counts(3)), 'Value', 1, 'Callback', @(~,~) obj.selectLayer());
            obj.Follow = uicontrol(checkboxStyle{:}, 'Parent', obj.Figure, ...
                'Units', 'normalized', 'Position', [0.79 0.19 0.20 0.03], 'String', 'Follow latest layer', 'Value', 1);
            if numel(plan.Axes) < 3
                set([obj.LayerSlider obj.Follow], 'Visible', 'off');
            else
                step = 1 / max(1, plan.Counts(3)-1);
                obj.LayerSlider.SliderStep = [step min(1, 5*step)];
            end
            obj.setStyle();
            obj.render();
            obj.PositionTimer = timer('Name', 'NV_LAB_newStripScanCrosshair', 'ExecutionMode', 'fixedSpacing', ...
                'Period', 0.5, 'BusyMode', 'drop', 'TimerFcn', @(~,~) obj.positionTick());
            start(obj.PositionTimer);
            obj.Constructed = true;
        end

        function attach(obj, run)
            obj.Run = run;
            setappdata(obj.Figure, 'ScanRun', run);
            obj.sync(run);
        end

        function sync(obj, run, stripOnly)
            if nargin < 3; stripOnly = false; end
            if ~isgraphics(obj.Figure); return; end
            if stripOnly && ~newStripScanShouldRefresh(run,obj.LastMeasured,obj.LastStatus)
                return
            end
            obj.Data = run.Data;
            obj.DataRange = run.IntensityRange;
            setappdata(obj.Figure, 'ScanData', struct('Plan', obj.Plan, 'Intensity', obj.Data, ...
                'Counts', run.Counts, 'IntegrationMs', run.IntegrationMs, 'Windows', run.Windows, ...
                'ChannelNames', {obj.Plan.ChannelNames}, ...
                'Measured', run.Measured, 'Status', run.Status, 'Message', run.Message, ...
                'ErrorReport', run.ErrorReport, 'Timing',run.Timing,'StartPosition',run.StartPosition));
            if obj.Follow.Value && run.Measured > obj.LastMeasured
                [~, sub] = NewStripScanPlan.point(obj.Plan, run.Measured);
                obj.Layer = sub(3);
                obj.LayerSlider.Value = obj.Layer;
            end
            newData = obj.LastMeasured ~= run.Measured;
            obj.LastMeasured = run.Measured;
            obj.LastStatus = run.Status;
            obj.StatusLabel.String = sprintf('%s | %d / %d | %s | %s', ...
                run.Status, run.Measured, obj.Plan.TotalPoints, obj.Plan.IntensityLabel, run.Message);
            obj.StopButton.Enable = BooleanHelper.boolToOnOff(run.Running);
            if newData; obj.render(); else; obj.crosshair(); end
        end

        function selectLayer(obj)
            obj.Layer = max(1, min(obj.Plan.Counts(3), round(obj.LayerSlider.Value)));
            obj.LayerSlider.Value = obj.Layer;
            obj.Follow.Value = false;
            obj.render();
        end

        function [text, xyz, value] = inspectPoint(obj, xy)
            [xyz, sub] = NewStripScanPlan.nearest(obj.Plan, xy, obj.Layer);
            value = obj.pointValue(sub);
            text = obj.pointText(xyz, value);
            obj.HoverLabel.String = ['Hover: ' text];
        end

        function selectChannel(obj, channel)
            validateattributes(channel, {'numeric'}, {'scalar','integer','>=',1, ...
                '<=',obj.Plan.ChannelCount + double(obj.Plan.ChannelCount == 2)});
            obj.Channel = channel;
            obj.ChannelControl.Value = channel;
            obj.render();
        end

        function pinPoint(obj, xy)
            [~, obj.Pinned] = NewStripScanPlan.nearest(obj.Plan, xy, obj.Layer);
            obj.drawPin();
        end

        function applyBounds(obj, bounds)
            next = NewStripScanPlan.region(obj.Plan, bounds);
            obj.ApplyRegion(next);
            obj.StatusLabel.String = 'Selected region applied to NEXT scan setup. Active scan parameters are unchanged.';
        end

        function stop(obj, returnToStart)
            if nargin < 2; returnToStart = false; end
            if ~isempty(obj.Run) && isvalid(obj.Run); obj.Run.stop(returnToStart); end
            if ~isempty(obj.MoveRun) && isvalid(obj.MoveRun); obj.MoveRun.stop(); end
        end

        function close(obj)
            obj.stop();
            obj.delete();
        end

        function delete(obj)
            obj.stop();
            if ~isempty(obj.PositionTimer) && isvalid(obj.PositionTimer)
                stop(obj.PositionTimer); delete(obj.PositionTimer);
            end
            if isgraphics(obj.Figure); delete(obj.Figure); end
        end
    end
    methods (Access = private)
        function abortConstruction(obj)
            if ~obj.Constructed; obj.delete(); end
        end
        function h = label(obj, pos, text)
            style = GuiComponent.PROP_TEXT_NO_BG;
            h = uicontrol(style{:}, 'Parent', obj.Figure, ...
                'Units', 'normalized', 'Position', pos, 'String', text, 'FontSize', 10);
        end

        function render(obj)
            displayed = obj.displayData(obj.Layer);
            if numel(obj.Plan.Axes) == 1
                obj.PlotHandle.YData = displayed(1,:,1);
            else
                data = displayed;
                obj.PlotHandle.CData = data;
                obj.PlotHandle.AlphaData = double(isfinite(data)); % unmeasured is transparent, never zero
            end
            if numel(obj.Plan.Axes) == 3
                names = 'XYZ'; a = obj.Plan.Axes(3);
                obj.LayerLabel.String = sprintf('Layer %d / %d | %s = %.4f um', ...
                    obj.Layer, obj.Plan.Counts(3), names(a), obj.Plan.Vectors{a}(obj.Layer));
            end
            obj.colorScale();
            obj.drawPin();
            obj.crosshair();
        end

        function colorScale(obj)
            maps = ImageScanResult.COLORMAP_OPTIONS;
            if ~isequal(obj.LastMap,obj.Map.Value)
                colormap(obj.Axes, lower(maps{obj.Map.Value}));
                obj.LastMap = obj.Map.Value;
            end
            if obj.Auto.Value
                limits = obj.DataRange(obj.Channel,:);
                if ~isempty(obj.Run) && isvalid(obj.Run) && obj.Run.Running
                    limits = obj.Run.IntensityRange(obj.Channel,:);
                end
                if any(~isfinite(limits)); limits = [0 1]; end
                if limits(1) == limits(2)
                    delta = max(1, abs(limits(1))*0.01);
                    limits = limits + [-delta delta];
                end
                minimum = sprintf('%.8g',limits(1)); maximum = sprintf('%.8g',limits(2));
                if ~strcmp(obj.Min.String,minimum); obj.Min.String = minimum; end
                if ~strcmp(obj.Max.String,maximum); obj.Max.String = maximum; end
            else
                limits = [str2double(obj.Min.String) str2double(obj.Max.String)];
                if any(~isfinite(limits)) || limits(1) >= limits(2)
                    obj.StatusLabel.String = 'Colour limits require finite Min < Max.';
                    return
                end
            end
            if ~isequal(obj.Axes.CLim,limits); caxis(obj.Axes,limits); end
        end

        function manualScale(obj)
            obj.Auto.Value = false;
            obj.colorScale();
        end

        function setStyle(obj)
            styles = obj.Style.String;
            axis(obj.Axes, lower(styles{obj.Style.Value}));
        end

        function [inside, xy] = cursor(obj)
            xy = obj.Axes.CurrentPoint(1, 1:2);
            hit = hittest(obj.Figure);
            hitAxes = ancestor(hit, 'axes');
            if isequal(hit, obj.Axes); hitAxes = hit; end
            inside = isequal(hitAxes, obj.Axes) && xy(1) >= obj.Axes.XLim(1) && xy(1) <= obj.Axes.XLim(2) ...
                && xy(2) >= obj.Axes.YLim(1) && xy(2) <= obj.Axes.YLim(2);
        end

        function hover(obj)
            [inside, xy] = obj.cursor();
            if ~isempty(obj.DragStart)
                obj.selectionRectangle(obj.DragStart, xy);
            end
            if ~inside; return; end
            obj.inspectPoint(xy);
        end

        function click(obj)
            [inside, xy] = obj.cursor();
            if ~inside || ~strcmp(obj.Figure.SelectionType, 'normal'); return; end
            mode = obj.CursorGroup.SelectedObject.Tag;
            switch mode
                case 'Marker'
                    obj.pinPoint(xy);
                case 'Zoom'
                    obj.DragStart = xy;
                case 'Move to'
                    obj.moveTo(xy);
            end
        end

        function drawPin(obj)
            if isempty(obj.Pinned); return; end
            sub = obj.Pinned;
            xyz = obj.Plan.Centre;
            indices = [sub(2) sub(1) sub(3)];
            for k = 1:numel(obj.Plan.Axes)
                a = obj.Plan.Axes(k); xyz(a) = obj.Plan.Vectors{a}(indices(k));
            end
            value = obj.pointValue(sub);
            obj.PinLabel.String = ['Pinned: ' obj.pointText(xyz, value)];
            obj.Pin.XData = xyz(obj.Plan.Axes(1));
            if numel(obj.Plan.Axes) == 1
                obj.Pin.YData = value;
            elseif sub(3) == obj.Layer
                obj.Pin.YData = xyz(obj.Plan.Axes(2));
            else
                obj.Pin.YData = NaN;
            end
        end

        function text = pointText(obj, xyz, value)
            if isnan(value)
                intensity = 'unmeasured';
            else
                choices = obj.ChannelControl.String;
                intensity = sprintf('%s | %s = %.6g %s', obj.Plan.IntensityLabel, ...
                    choices{obj.Channel}, value, obj.Plan.IntensityUnits);
            end
            text = sprintf('X %.4f | Y %.4f | Z %.4f um | %s', xyz, intensity);
        end

        function data = displayData(obj, layer)
            source = obj.Data;
            if ~isempty(obj.Run) && isvalid(obj.Run) && obj.Run.Running
                source = obj.Run.Data; % Hover/pins use the newest data between renders.
            end
            if nargin > 1; source = source(:,:,layer,:); end
            if obj.Channel > obj.Plan.ChannelCount
                data = sum(source, 4); % NaNs stay blank, including Sum.
            else
                data = source(:,:,:,obj.Channel);
            end
        end

        function value = pointValue(obj, sub)
            source = obj.Data;
            if ~isempty(obj.Run) && isvalid(obj.Run) && obj.Run.Running; source = obj.Run.Data; end
            index = sub2ind(obj.Plan.Shape,sub(1),sub(2),sub(3));
            if obj.Channel > obj.Plan.ChannelCount
                value = source(index) + source(index+obj.Plan.TotalPoints);
            else
                value = source(index+(obj.Channel-1)*obj.Plan.TotalPoints);
            end
        end

        function selectionRectangle(obj, from, to)
            x = sort([from(1) to(1)]);
            y = sort([from(2) to(2)]);
            if numel(obj.Plan.Axes) == 1; y = obj.Axes.YLim; end
            obj.Selection.XData = [x(1) x(2) x(2) x(1) x(1)];
            obj.Selection.YData = [y(1) y(1) y(2) y(2) y(1)];
        end

        function endRegion(obj)
            if isempty(obj.DragStart); return; end
            from = obj.DragStart;
            obj.DragStart = [];
            to = obj.Axes.CurrentPoint(1, 1:2);
            try
                obj.applyBounds([from(:) to(:)]);
            catch err
                obj.StatusLabel.String = err.message;
            end
        end

        function key(obj, event)
            if strcmp(event.Key, 'escape')
                obj.DragStart = [];
                obj.Selection.XData = NaN; obj.Selection.YData = NaN;
            end
        end

        function moveTo(obj, xy)
            if isappdata(groot, 'NV_LAB_newStripScanLease')
                obj.StatusLabel.String = 'Move to unavailable while a scan or move is active.';
                return
            end
            target = obj.Plan.Centre;
            target(obj.Plan.Axes(1)) = xy(1);
            if numel(obj.Plan.Axes) >= 2; target(obj.Plan.Axes(2)) = xy(2); end
            if numel(obj.Plan.Axes) == 3
                a = obj.Plan.Axes(3); target(a) = obj.Plan.Vectors{a}(obj.Layer);
            end
            movePlan = obj.Plan;
            movePlan.Centre = target;
            movePlan.Vectors = num2cell(target);
            movePlan.Counts = [1 1 1]; movePlan.Shape = [1 1 1]; movePlan.TotalPoints = 1;
            movePlan.ReturnToCentre = false; movePlan.Mode = 'move';
            obj.MoveRun = NewStripScanRunner(movePlan, newStripScanStageInterface(obj.Figure), []);
            obj.MoveRun.Finished = @(r) obj.moveFinished(r);
            if obj.MoveRun.start()
                obj.StatusLabel.String = 'Moving the REAL stage to the clicked position...';
                obj.StopButton.Enable = 'on';
            end
        end

        function moveFinished(obj, run)
            if ~isgraphics(obj.Figure); return; end
            obj.StatusLabel.String = run.Message;
            obj.StopButton.Enable = 'off';
            obj.crosshair();
        end

        function positionTick(obj)
            % The active plot updates its measured-position line with each strip.
            % Previous result windows must not repaint during another scan/move.
            % Keep the separate SmarAct monitor live; this cache-only timer resumes
            % when motion ownership is released, without touching hardware.
            if isappdata(groot,'NV_LAB_newStripScanLease') || ...
                    (~isempty(obj.Run) && isvalid(obj.Run) && obj.Run.Running)
                return
            end
            obj.crosshair();
        end

        function crosshair(obj)
            if ~isgraphics(obj.Figure); return; end
            pos = [NaN NaN NaN]; stamp = -Inf;
            sm = findall(groot, '-depth', 1, 'Type', 'figure', 'Tag', 'NV_LAB_newScanWindow');
            if ~isempty(sm)
                candidate = getappdata(sm(1), 'lastPos');
                time = getappdata(sm(1), 'lastPosTime');
                if numel(candidate) == 3 && isa(time, 'datetime')
                    pos = candidate; stamp = datenum(time);
                end
            end
            read = getappdata(groot, 'NV_LAB_newStripScanPosition');
            if isstruct(read) && read.Time > stamp
                pos = read.Position; stamp = read.Time;
            end
            stale = (now - stamp) * 86400 > 2;
            suffix = ''; if stale; suffix = ' (last read; stale)'; end
            x = pos(obj.Plan.Axes(1));
            visible = all(isfinite(pos)) && ~stale;
            if numel(obj.Plan.Axes) == 3
                a = obj.Plan.Axes(3);
                visible = visible && abs(pos(a)-obj.Plan.Vectors{a}(obj.Layer)) <= obj.Plan.PositionToleranceUm;
            end
            signature = {pos,stale,visible,obj.Axes.XLim,obj.Axes.YLim};
            if isequaln(obj.LastCrosshair,signature); return; end
            obj.LastCrosshair = signature;
            obj.PositionLabel.String = sprintf('Stage: X %.4f | Y %.4f | Z %.4f um%s',pos,suffix);
            obj.CrossX.XData = [x x]; obj.CrossX.YData = obj.Axes.YLim;
            if numel(obj.Plan.Axes) >= 2
                y = pos(obj.Plan.Axes(2));
                obj.CrossY.XData = obj.Axes.XLim; obj.CrossY.YData = [y y];
            end
            obj.CrossX.Visible = BooleanHelper.boolToOnOff(visible);
            obj.CrossY.Visible = BooleanHelper.boolToOnOff(visible && numel(obj.Plan.Axes) >= 2);
        end

        function saveData(obj)
            [file, path] = uiputfile('*.mat', 'Save Strip scan data');
            if isequal(file, 0); return; end
            if ~isempty(obj.Run) && isvalid(obj.Run); obj.sync(obj.Run); end
            scan = getappdata(obj.Figure, 'ScanData'); %#ok<NASGU>
            save(fullfile(path, file), 'scan');
        end
    end
end
