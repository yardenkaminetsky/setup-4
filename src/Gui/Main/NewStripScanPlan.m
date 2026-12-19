classdef NewStripScanPlan
    % Pure coordinate mapping for the new-button scanner; no device access.
    % Positions/vectors: physical XYZ in um. Order 1 is the fast strip axis.
    % Images are data(row=order 2, column=order 1, layer=order 3), Y upwards.
    methods (Static)
        function plan = build(config)
            plan = config; % A value snapshot: later form edits cannot change it.
            validateattributes(plan.Centre, {'numeric'}, {'real','finite','size',[1 3]});
            plan.Centre = double(plan.Centre);
            validateattributes(plan.Order, {'numeric'}, {'integer','nonnegative','size',[1 3]});
            n = nnz(plan.Order);
            assert(n > 0 && isequal(sort(plan.Order(plan.Order > 0)), 1:n), ...
                'NewStripScan:Order', 'Select distinct scan orders without gaps.');
            plan.Axes = zeros(1, n);
            plan.Counts = ones(1, 3);
            for k = 1:n
                plan.Axes(k) = find(plan.Order == k);
            end
            for a = 1:3
                v = plan.Vectors{a};
                validateattributes(v, {'numeric'}, {'real','finite','vector','nonempty'});
                v = double(v(:)');
                assert(all(diff(v) > 0), 'NewStripScan:Vector', 'Scan positions must increase.');
                if plan.Order(a) == 0
                    assert(numel(v) == 1 && v == plan.Centre(a), ...
                        'NewStripScan:Fixed', 'An inactive axis must stay at its centre.');
                else
                    plan.Counts(plan.Order(a)) = numel(v);
                end
                plan.Vectors{a} = v;
            end
            validateattributes(plan.IntegrationMs, {'numeric'}, {'real','finite','scalar','positive'});
            validateattributes(plan.SettleMs, {'numeric'}, {'real','finite','scalar','nonnegative'});
            plan.TotalPoints = prod(plan.Counts);
            assert(plan.TotalPoints <= 2e6, 'NewStripScan:Size', ...
                'At most 2,000,000 points per scan. Reduce ranges or increase steps.');
            plan.Shape = [plan.Counts(2) plan.Counts(1) plan.Counts(3)];
            plan.Mode = 'scan';
            if ~isfield(plan, 'Acquisition'); plan.Acquisition = 'Random'; end
            if ~isfield(plan, 'Detector'); plan.Detector = 'SPCM1'; end
            if ~isfield(plan, 'WindowUs'); plan.WindowUs = 50; end
            if ~isfield(plan, 'GapUs'); plan.GapUs = 50; end
            assert(any(strcmp(plan.Acquisition, {'Random','Naive (direct)'})), ...
                'NewStripScan:Acquisition', 'Unknown intensity acquisition mode.');
            assert(any(strcmp(plan.Detector, {'SPCM1','SPCM2','Both'})), ...
                'NewStripScan:Detector', 'Select SPCM1, SPCM2 or Both.');
            plan.ChannelNames = {plan.Detector};
            if strcmp(plan.Detector, 'Both'); plan.ChannelNames = {'SPCM1','SPCM2'}; end
            plan.ChannelCount = numel(plan.ChannelNames);
            plan.Simulated = strcmp(plan.Acquisition, 'Random');
            plan.Units = 'um';
            plan.IntensityUnits = 'simulated a.u.';
            plan.IntensityLabel = 'SIMULATED intensity (a.u.)';
            if ~plan.Simulated
                assert(any(strcmp(plan.Laser, {'Green','Red'})), ...
                    'NewStripScan:Laser', 'Select Green or Red AOM.');
                NewStripScanAcquisition.timing(plan); % Pure validation; no hardware access.
                plan.IntensityUnits = 'kcps';
                plan.IntensityLabel = 'MEASURED intensity (kcps)';
            end
            plan.PositionToleranceUm = 0.0025; % Layer crosshair display only; never a motion-completion check.
            plan.MoveTimeoutSeconds = 60;
        end

        function [xyz, sub, linear] = point(plan, number)
            % Execution order may snake, storage/plot coordinates always increase.
            validateattributes(number, {'numeric'}, {'scalar','integer','>=',1,'<=',plan.TotalPoints});
            fast = mod(number - 1, plan.Counts(1)) + 1;
            strip = floor((number - 1) / plan.Counts(1));
            slow = mod(strip, plan.Counts(2)) + 1;
            layer = floor(strip / plan.Counts(2)) + 1;
            if plan.BackAndForth && mod(strip, 2) == 1
                fast = plan.Counts(1) + 1 - fast;
            end
            sub = [slow fast layer];
            linear = sub2ind(plan.Shape, slow, fast, layer);
            xyz = plan.Centre;
            indices = [fast slow layer];
            for k = 1:numel(plan.Axes)
                a = plan.Axes(k);
                xyz(a) = plan.Vectors{a}(indices(k));
            end
        end

        function [xyz, sub, linear] = nearest(plan, xy, layer)
            % Plot x/y -> physical axes, including non-XY and reversed orders.
            sub = [1 1 layer];
            a = plan.Axes(1);
            [~, sub(2)] = min(abs(plan.Vectors{a} - xy(1)));
            if numel(plan.Axes) >= 2
                a = plan.Axes(2);
                [~, sub(1)] = min(abs(plan.Vectors{a} - xy(2)));
            end
            xyz = plan.Centre;
            indices = [sub(2) sub(1) sub(3)];
            for k = 1:numel(plan.Axes)
                a = plan.Axes(k);
                xyz(a) = plan.Vectors{a}(indices(k));
            end
            linear = sub2ind(plan.Shape, sub(1), sub(2), sub(3));
        end

        function next = region(plan, bounds)
            % Snap selected bounds to this result's grid; retain steps/order.
            next = plan;
            for k = 1:min(numel(plan.Axes), 2)
                a = plan.Axes(k);
                v = plan.Vectors{a};
                limits = sort(bounds(k, :));
                [~, lo] = min(abs(v - limits(1)));
                [~, hi] = min(abs(v - limits(2)));
                assert(hi > lo, 'NewStripScan:Region', 'Select at least two points per displayed axis.');
                next.Vectors{a} = v(lo:hi);
                next.Centre(a) = (v(lo) + v(hi)) / 2;
            end
        end
    end
end
