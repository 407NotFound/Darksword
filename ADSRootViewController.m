#import "ADSRootViewController.h"
#import "ADSDarkEngine.h"
#import "sandbox_escape.h"
#import "kutils.h"
#import "vnode.h"
#include <dirent.h>
#include <limits.h>
#include <unistd.h>
#include <sys/stat.h>

static NSString * const kADSStandoff2BundleID = @"com.axlebolt.standoff2";
static NSString * const kADSCachedStandoff2PlistKey = @"ADS.cachedStandoff2InfoPlist";

// MARK: - Color Palette

static UIColor *ADSColor(CGFloat white, CGFloat alpha) {
    return [UIColor colorWithWhite:white alpha:alpha];
}

static UIColor *ADSAccent(CGFloat alpha) {
    return [UIColor colorWithWhite:0.96 alpha:alpha];
}

static UIColor *ADSText(CGFloat alpha) {
    return [UIColor colorWithWhite:0.94 alpha:alpha];
}

// MARK: - Animated Background

@interface ADSBackgroundView : UIView
@property (nonatomic, assign) CGFloat phase;
@end

@implementation ADSBackgroundView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = ADSColor(0.025, 1.0);
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(context, ADSColor(0.025, 1.0).CGColor);
    CGContextFillRect(context, rect);

    CGContextSetStrokeColorWithColor(context, ADSColor(1.0, 0.035).CGColor);
    CGContextSetLineWidth(context, 0.5);
    for (CGFloat y = 0; y < rect.size.height; y += 72.0) {
        CGContextMoveToPoint(context, 0, y);
        CGContextAddLineToPoint(context, rect.size.width, y);
    }
    CGContextStrokePath(context);
}

@end

// MARK: - Accent Divider View

@interface ADSAccentDivider : UIView
@end

@implementation ADSAccentDivider

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) self.backgroundColor = UIColor.clearColor;
    return self;
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(ctx, ADSColor(1.0, 0.16).CGColor);
    CGContextFillRect(ctx, CGRectMake(0, CGRectGetMidY(rect), rect.size.width, 0.5));
}

@end

// MARK: - Controller Interface

@interface ADSRootViewController ()
@property (nonatomic, strong) NSString *foundGamePath;
@property (nonatomic, strong) UILabel *headlineLabel;
@property (nonatomic, strong) UILabel *statusDotLabel;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressFill;
@property (nonatomic, strong) CAGradientLayer *progressGradient;
@property (nonatomic, strong) NSLayoutConstraint *progressFillWidth;
@property (nonatomic, strong) UILabel *percentLabel;
@property (nonatomic, strong) UIButton *runButton;
@property (nonatomic, strong) ADSDarkEngine *darkEngine;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) BOOL finished;
// Хранит пары @[@(orig_vnode), @(orig_v_data)] для restore при dealloc
@property (nonatomic, strong) NSMutableArray *redirectedVnodes;
@property (nonatomic, strong) dispatch_queue_t vnodeQueue;
@end

@implementation ADSRootViewController

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = ADSColor(0.025, 1.0);
    self.darkEngine = [ADSDarkEngine new];
    self.redirectedVnodes = [NSMutableArray array];
    self.vnodeQueue = dispatch_queue_create("ads.vnode.sync", DISPATCH_QUEUE_SERIAL);

    ADSBackgroundView *background = [ADSBackgroundView new];
    background.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:background];
    [NSLayoutConstraint activateConstraints:@[
        [background.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [background.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [background.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [background.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];

    UIStackView *root = [UIStackView new];
    root.axis = UILayoutConstraintAxisVertical;
    root.alignment = UIStackViewAlignmentFill;
    root.spacing = 10;
    root.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:root];

    [root addArrangedSubview:[self headerView]];
    [root addArrangedSubview:[self panelView]];
    [root addArrangedSubview:[self buttonRowView]];

    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [root.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:16],
        [root.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [root.topAnchor constraintEqualToAnchor:guide.topAnchor constant:8],
        [root.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-12],
    ]];

    // Copy logs button
    UIButton *copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [copyBtn setTitle:@"COPY" forState:UIControlStateNormal];
    [copyBtn setTitleColor:ADSText(0.62) forState:UIControlStateNormal];
    copyBtn.titleLabel.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightSemibold];
    copyBtn.translatesAutoresizingMaskIntoConstraints = NO;
    copyBtn.backgroundColor = ADSColor(0.08, 1.0);
    copyBtn.layer.cornerRadius = 8;
    copyBtn.layer.borderWidth = 0.5;
    copyBtn.layer.borderColor = ADSColor(1.0, 0.14).CGColor;
    [copyBtn addTarget:self action:@selector(copyLogs) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:copyBtn];
    [NSLayoutConstraint activateConstraints:@[
        [copyBtn.widthAnchor constraintEqualToConstant:48],
        [copyBtn.heightAnchor constraintEqualToConstant:30],
        [copyBtn.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-16],
        [copyBtn.topAnchor constraintEqualToAnchor:guide.topAnchor constant:8],
    ]];

    [self resetInterface];
    [self animateIn:root];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(ads_restoreVnodes)
                                                 name:UIApplicationWillTerminateNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(ads_restoreVnodes)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
}

// MARK: - Header

- (UIView *)headerView {
    UIView *view = [UIView new];
    [view.heightAnchor constraintEqualToConstant:68].active = YES;

    UILabel *icon = [UILabel new];
    icon.text = @"DS";
    icon.textColor = ADSText(0.42);
    icon.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightSemibold];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:icon];

    UILabel *title = [UILabel new];
    title.text = @"DarkSword";
    title.textColor = ADSText(0.97);
    title.font = [UIFont systemFontOfSize:28 weight:UIFontWeightSemibold];
    title.textAlignment = NSTextAlignmentCenter;
    title.adjustsFontSizeToFitWidth = YES;
    title.minimumScaleFactor = 0.78;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:title];

    UILabel *subtitle = [UILabel new];
    subtitle.text = @"SYSTEM CONSOLE";
    subtitle.textColor = ADSText(0.36);
    subtitle.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    subtitle.textAlignment = NSTextAlignmentCenter;
    NSMutableAttributedString *subtitleAttr = [[NSMutableAttributedString alloc] initWithString:subtitle.text ?: @""];
[subtitleAttr addAttribute:NSKernAttributeName value:@(2.5) range:NSMakeRange(0, subtitleAttr.length)];
subtitle.attributedText = subtitleAttr;

    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:subtitle];

    // Акцентный разделитель под заголовком
    ADSAccentDivider *divider = [ADSAccentDivider new];
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:divider];

    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],

        [title.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
        [title.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
        [title.centerYAnchor constraintEqualToAnchor:view.centerYAnchor constant:-8],

        [subtitle.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
        [subtitle.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
        [subtitle.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:5],

        [divider.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:40],
        [divider.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-40],
        [divider.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
        [divider.heightAnchor constraintEqualToConstant:1],
    ]];

    return view;
}

// MARK: - Panel

- (UIView *)panelView {
    UIView *panel = [UIView new];
    panel.backgroundColor = ADSColor(0.07, 0.98);
    panel.layer.cornerRadius = 14;
    panel.layer.borderWidth = 0.5;
    panel.layer.borderColor = ADSColor(1.0, 0.13).CGColor;
    panel.layer.shadowColor = UIColor.blackColor.CGColor;
    panel.layer.shadowOpacity = 0.28;
    panel.layer.shadowRadius = 18;
    panel.layer.shadowOffset = CGSizeMake(0, 10);
    [panel.heightAnchor constraintGreaterThanOrEqualToConstant:260].active = YES;

    UIStackView *content = [UIStackView new];
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 14;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:content];

    // Headline row со статусной точкой
    UIView *headlineRow = [UIView new];
    [content addArrangedSubview:headlineRow];

    self.statusDotLabel = [UILabel new];
    self.statusDotLabel.text = @"●";
    self.statusDotLabel.font = [UIFont systemFontOfSize:10];
    self.statusDotLabel.textColor = ADSAccent(0.85);
    self.statusDotLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [headlineRow addSubview:self.statusDotLabel];

    self.headlineLabel = [self label:@"Ready" size:26 weight:UIFontWeightSemibold alpha:0.94 alignment:NSTextAlignmentCenter];
    self.headlineLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.headlineLabel.adjustsFontSizeToFitWidth = YES;
    self.headlineLabel.minimumScaleFactor = 0.78;
    [headlineRow addSubview:self.headlineLabel];

    [NSLayoutConstraint activateConstraints:@[
        [headlineRow.heightAnchor constraintEqualToConstant:34],
        [self.headlineLabel.centerXAnchor constraintEqualToAnchor:headlineRow.centerXAnchor],
        [self.headlineLabel.centerYAnchor constraintEqualToAnchor:headlineRow.centerYAnchor],
        [self.headlineLabel.leadingAnchor constraintEqualToAnchor:headlineRow.leadingAnchor],
        [self.headlineLabel.trailingAnchor constraintEqualToAnchor:headlineRow.trailingAnchor],
        [self.statusDotLabel.trailingAnchor constraintEqualToAnchor:headlineRow.centerXAnchor constant:-52],
        [self.statusDotLabel.centerYAnchor constraintEqualToAnchor:headlineRow.centerYAnchor constant:1],
    ]];

    // Log container
    UIView *logContainer = [UIView new];
    logContainer.backgroundColor = ADSColor(0.025, 0.92);
    logContainer.layer.cornerRadius = 10;
    logContainer.layer.borderWidth = 0.5;
    logContainer.layer.borderColor = ADSColor(1.0, 0.10).CGColor;
    [content addArrangedSubview:logContainer];

    self.logView = [UITextView new];
    self.logView.translatesAutoresizingMaskIntoConstraints = NO;
    self.logView.backgroundColor = UIColor.clearColor;
    self.logView.textColor = ADSText(0.72);
    self.logView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.logView.editable = NO;
    self.logView.selectable = NO;
    self.logView.scrollEnabled = YES;
    self.logView.textAlignment = NSTextAlignmentLeft;
    self.logView.showsVerticalScrollIndicator = YES;
    self.logView.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    self.logView.textContainerInset = UIEdgeInsetsMake(16, 16, 16, 16);
    self.logView.textContainer.lineFragmentPadding = 0;
    [logContainer addSubview:self.logView];

    // Progress row
    UIStackView *progressRow = [UIStackView new];
    progressRow.axis = UILayoutConstraintAxisHorizontal;
    progressRow.alignment = UIStackViewAlignmentCenter;
    progressRow.spacing = 10;
    [content addArrangedSubview:progressRow];

    self.progressTrack = [UIView new];
    self.progressTrack.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    self.progressTrack.layer.cornerRadius = 4;
    self.progressTrack.clipsToBounds = YES;
    [progressRow addArrangedSubview:self.progressTrack];

    self.progressFill = [UIView new];
    self.progressFill.translatesAutoresizingMaskIntoConstraints = NO;
    self.progressFill.layer.cornerRadius = 4;
    self.progressFill.clipsToBounds = YES;
    [self.progressTrack addSubview:self.progressFill];

    // Градиентная заливка прогресса
    self.progressGradient = [CAGradientLayer layer];
    self.progressGradient.colors = @[
        (__bridge id)ADSColor(1.0, 1.0).CGColor,
        (__bridge id)ADSColor(0.62, 1.0).CGColor,
    ];
    self.progressGradient.startPoint = CGPointMake(0, 0.5);
    self.progressGradient.endPoint = CGPointMake(1, 0.5);
    [self.progressFill.layer addSublayer:self.progressGradient];

    self.percentLabel = [self label:@"0%" size:13 weight:UIFontWeightMedium alpha:0.55 alignment:NSTextAlignmentRight];
    [self.percentLabel.widthAnchor constraintEqualToConstant:42].active = YES;
    [progressRow addArrangedSubview:self.percentLabel];

    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:14],
        [content.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-14],
        [content.topAnchor constraintEqualToAnchor:panel.topAnchor constant:14],
        [content.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-14],
        [logContainer.heightAnchor constraintGreaterThanOrEqualToConstant:120],
        [self.logView.leadingAnchor constraintEqualToAnchor:logContainer.leadingAnchor],
        [self.logView.trailingAnchor constraintEqualToAnchor:logContainer.trailingAnchor],
        [self.logView.topAnchor constraintEqualToAnchor:logContainer.topAnchor],
        [self.logView.bottomAnchor constraintEqualToAnchor:logContainer.bottomAnchor],
        [self.progressTrack.heightAnchor constraintEqualToConstant:7],
        [self.progressFill.leadingAnchor constraintEqualToAnchor:self.progressTrack.leadingAnchor],
        [self.progressFill.topAnchor constraintEqualToAnchor:self.progressTrack.topAnchor],
        [self.progressFill.bottomAnchor constraintEqualToAnchor:self.progressTrack.bottomAnchor],
    ]];

    self.progressFillWidth = [self.progressFill.widthAnchor constraintEqualToConstant:0];
    self.progressFillWidth.active = YES;

    return panel;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.progressGradient.frame = self.progressFill.bounds;
    if (!self.running && !self.finished && self.progressFillWidth.constant == 0) {
        self.progressFillWidth.constant = 0;
    }
}

// MARK: - Button Row

- (UIView *)buttonRowView {
    UIStackView *row = [UIStackView new];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 12;
    row.distribution = UIStackViewDistributionFillEqually;

    UIButton *telegram = [self buttonWithTitle:@"Telegram" primary:NO];
    [telegram addTarget:self action:@selector(openTelegram) forControlEvents:UIControlEventTouchUpInside];
    [telegram addTarget:self action:@selector(buttonPressDown:) forControlEvents:UIControlEventTouchDown];
    [telegram addTarget:self action:@selector(buttonPressUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];

    self.runButton = [self buttonWithTitle:@"Run Preview" primary:YES];
    [self.runButton addTarget:self action:@selector(runSequence) forControlEvents:UIControlEventTouchUpInside];
    [self.runButton addTarget:self action:@selector(buttonPressDown:) forControlEvents:UIControlEventTouchDown];
    [self.runButton addTarget:self action:@selector(buttonPressUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];

    [row addArrangedSubview:telegram];
    [row addArrangedSubview:self.runButton];

    [row.heightAnchor constraintEqualToConstant:52].active = YES;
    return row;
}

// MARK: - Button Factory

- (UIButton *)buttonWithTitle:(NSString *)title primary:(BOOL)primary {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:ADSText(0.94) forState:UIControlStateNormal];
    [button setTitleColor:ADSText(0.30) forState:UIControlStateDisabled];
    button.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.75;

    button.layer.cornerRadius = 10;
    button.layer.borderWidth = 0.5;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.18;
    button.layer.shadowRadius = 10;
    button.layer.shadowOffset = CGSizeMake(0, 5);

    if (primary) {
        button.backgroundColor = ADSColor(0.94, 1.0);
        [button setTitleColor:ADSColor(0.03, 1.0) forState:UIControlStateNormal];
        [button setTitleColor:ADSColor(0.35, 1.0) forState:UIControlStateDisabled];
        button.layer.borderColor = ADSColor(1.0, 0.90).CGColor;
    } else {
        button.backgroundColor = ADSColor(0.09, 1.0);
        button.layer.borderColor = ADSColor(1.0, 0.12).CGColor;
    }

    return button;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Обновляем фреймы градиентов кнопок после layout
    for (UIView *v in self.view.subviews) {
        [self updateGradientLayersInView:v];
    }
}

- (void)updateGradientLayersInView:(UIView *)view {
    for (CALayer *layer in view.layer.sublayers) {
        if ([layer isKindOfClass:[CAGradientLayer class]] && [layer.name isEqualToString:@"primaryGrad"]) {
            layer.frame = view.bounds;
        }
    }
    for (UIView *sub in view.subviews) {
        [self updateGradientLayersInView:sub];
    }
}

// MARK: - Label Factory

- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight alpha:(CGFloat)alpha alignment:(NSTextAlignment)alignment {
    UILabel *label = [UILabel new];
    label.text = text;
    label.textColor = ADSText(alpha);
    label.font = [UIFont systemFontOfSize:size weight:weight];
    label.textAlignment = alignment;
    label.numberOfLines = 1;
    return label;
}

// MARK: - Interface State

- (void)resetInterface {
    [self setHeadline:@"Ready" animated:NO];
    [self updateStatusDotForState:@"ready"];
    self.logView.text = [NSString stringWithFormat:@"[00.000] boot: interface ready\n[00.004] dark: %@ modules staged\n[00.011] profile: %@ mode\n",
                         @(self.darkEngine.moduleNames.count),
                         self.darkEngine.modeLabel];
    [self setProgressValue:0 animated:NO];
}

- (void)updateStatusDotForState:(NSString *)state {
    if ([state isEqualToString:@"running"]) {
        self.statusDotLabel.textColor = ADSColor(1.0, 0.95);
    } else if ([state isEqualToString:@"done"]) {
        self.statusDotLabel.textColor = ADSColor(0.78, 0.95);
    } else if ([state isEqualToString:@"failed"]) {
        self.statusDotLabel.textColor = ADSColor(0.46, 0.95);
    } else {
        self.statusDotLabel.textColor = ADSColor(0.64, 0.80);
    }
}

- (void)setHeadline:(NSString *)text animated:(BOOL)animated {
    void (^changes)(void) = ^{
        self.headlineLabel.text = text;
        self.headlineLabel.transform = CGAffineTransformIdentity;
        self.headlineLabel.alpha = 0.94;
    };

    if (!animated) { changes(); return; }

    [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.headlineLabel.alpha = 0.0;
        self.headlineLabel.transform = CGAffineTransformMakeTranslation(0, -5);
    } completion:^(BOOL finished) {
        self.headlineLabel.text = text;
        self.headlineLabel.transform = CGAffineTransformMakeTranslation(0, 5);
        [UIView animateWithDuration:0.26 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.headlineLabel.alpha = 0.94;
            self.headlineLabel.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
}

- (void)appendLog:(NSString *)line {
    NSString *current = self.logView.text ?: @"";
    self.logView.text = [current stringByAppendingFormat:@"%@\n", line];
    NSRange bottom = NSMakeRange(self.logView.text.length, 0);
    [self.logView scrollRangeToVisible:bottom];
}

- (void)setProgressValue:(CGFloat)value animated:(BOOL)animated {
    [self.view layoutIfNeeded];
    CGFloat width = self.progressTrack.bounds.size.width * value;
    self.progressFillWidth.constant = width;

    NSInteger percent = (NSInteger)lrint(value * 100.0);
    self.percentLabel.text = [NSString stringWithFormat:@"%ld%%", (long)percent];
    // Подсветка процента при росте
    self.percentLabel.textColor = value > 0 ? ADSAccent(0.85) : ADSText(0.45);

    if (animated) {
        [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0.2 options:UIViewAnimationOptionCurveEaseOut animations:^{
            [self.view layoutIfNeeded];
            self.progressGradient.frame = self.progressFill.bounds;
        } completion:nil];

        self.percentLabel.transform = CGAffineTransformMakeScale(0.96, 0.96);
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.percentLabel.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

- (void)buttonPressDown:(UIButton *)button {
    if (!button.enabled) return;
    [UIView animateWithDuration:0.16 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.25 options:UIViewAnimationOptionCurveEaseOut animations:^{
        button.transform = CGAffineTransformMakeScale(0.978, 0.978);
        button.alpha = 0.82;
    } completion:nil];
}

- (void)buttonPressUp:(UIButton *)button {
    [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.80 initialSpringVelocity:0.35 options:UIViewAnimationOptionCurveEaseOut animations:^{
        button.transform = CGAffineTransformIdentity;
        button.alpha = button.enabled ? 1.0 : 0.80;
    } completion:nil];
}

- (void)setRunButtonDisabledLookWithTitle:(NSString *)title {
    [self.runButton setTitle:title forState:UIControlStateNormal];
    [self.runButton setTitle:title forState:UIControlStateDisabled];
    self.runButton.enabled = NO;
    [UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        // Убираем акцентное свечение когда кнопка задизейблена
        self.runButton.layer.shadowOpacity = 0.05;
        self.runButton.alpha = 0.72;
    } completion:nil];
}

// MARK: - Standoff2 Path Discovery

- (NSString *)ads_cachedStandoff2InfoPlist {
    NSString *cached = [[NSUserDefaults standardUserDefaults] stringForKey:kADSCachedStandoff2PlistKey];
    if (cached.length && access(cached.fileSystemRepresentation, R_OK) == 0) {
        return cached;
    }
    return nil;
}

- (void)ads_cacheStandoff2InfoPlist:(NSString *)path {
    if (!path.length) return;
    [[NSUserDefaults standardUserDefaults] setObject:path forKey:kADSCachedStandoff2PlistKey];
}

- (NSString *)ads_standoff2InfoPlistFromWorkspace {
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsClass) return nil;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id workspace = [wsClass performSelector:NSSelectorFromString(@"defaultWorkspace")];
    if (!workspace) return nil;

    SEL appsSel = NSSelectorFromString(@"allInstalledApplications");
    if (![workspace respondsToSelector:appsSel]) {
        appsSel = NSSelectorFromString(@"allApplications");
    }
    if (![workspace respondsToSelector:appsSel]) return nil;

    for (NSDictionary *app in [workspace performSelector:appsSel]) {
        if (![app isKindOfClass:[NSDictionary class]]) continue;
        NSString *bundleID = app[@"CFBundleIdentifier"] ?: app[@"BundleIdentifier"];
        if (![bundleID isEqualToString:kADSStandoff2BundleID]) continue;

        NSString *bundlePath = app[@"Path"] ?: app[@"BundlePath"] ?: app[@"CFBundlePath"];
        if (!bundlePath.length) continue;
        return [bundlePath stringByAppendingPathComponent:@"Info.plist"];
    }
#pragma clang diagnostic pop
    return nil;
}

- (NSString *)ads_standoff2InfoPlistInContainer:(const char *)basePath {
    DIR *root = opendir(basePath);
    if (!root) return nil;

    const char *appFolder = "Standoff2.app";
    struct dirent *entry = NULL;
    char plistPath[PATH_MAX];

    while ((entry = readdir(root)) != NULL) {
        if (entry->d_name[0] == '.') continue;

        int written = snprintf(plistPath, sizeof(plistPath), "%s/%s/%s/Info.plist",
                               basePath, entry->d_name, appFolder);
        if (written <= 0 || written >= (int)sizeof(plistPath)) continue;
        if (access(plistPath, R_OK) != 0) continue;

        NSString *plist = [NSString stringWithUTF8String:plistPath];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:plist];
        if ([info[@"CFBundleIdentifier"] isEqualToString:kADSStandoff2BundleID]) {
            closedir(root);
            return plist;
        }
    }

    closedir(root);
    return nil;
}

- (NSString *)ads_findStandoff2InfoPlist {
    NSString *cached = [self ads_cachedStandoff2InfoPlist];
    if (cached) return cached;

    NSString *found = [self ads_standoff2InfoPlistFromWorkspace];
    if (!found) {
        const char *bases[] = {
            "/private/var/containers/Bundle/Application",
            "/var/containers/Bundle/Application",
            NULL
        };
        for (int i = 0; bases[i] != NULL && !found; i++) {
            if (access(bases[i], R_OK) == 0) {
                found = [self ads_standoff2InfoPlistInContainer:bases[i]];
            }
        }
    }

    if (found) {
        [self ads_cacheStandoff2InfoPlist:found];
    }
    return found;
}

// MARK: - Run Sequence

- (void)runSequence {
    if (self.running || self.finished) return;
    self.running = YES;
    [self setHeadline:@"Running" animated:YES];
    [self updateStatusDotForState:@"running"];
    [self setRunButtonDisabledLookWithTitle:@"Running..."];
    [self setProgressValue:0 animated:NO];
    self.logView.text = @"";

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            self.logView.text = @"";
            [self appendLog:[NSString stringWithFormat:@"[*] Build %s %s", __DATE__, __TIME__]];
            [self appendLog:@"[00.000] [+] Initializing DarkSword exploit chain..."];
            [self setProgressValue:0.1 animated:YES];
        });

        dispatch_async(dispatch_get_main_queue(), ^{
            [self appendLog:@"[+] kexploit_opa334: launching..."];
        });
        int kret = kexploit_opa334();
        dispatch_async(dispatch_get_main_queue(), ^{
            [self appendLog:[NSString stringWithFormat:@"[+] kexploit_opa334 ret: %d", kret]];
            [self setProgressValue:0.4 animated:YES];
        });
        BOOL success = (kret == 0);

        if (success) {
            uint64_t self_proc = proc_find(getpid());
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"[*] self_proc: 0x%llx", self_proc]];
            });

            // proc_find returns (uint64_t)-1 on failure.
            // sandbox_escape only checks !self_proc (zero), so -1 slips through
            // and causes a kernel read at 0xFFFFFFFFFFFFFFFF+offset -> kernel panic.
            if (self_proc == 0 || self_proc == (uint64_t)-1) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self appendLog:@"[-] proc_find failed — cannot continue"];
                    [self appendLog:@"[-] Exploit failed"];
                    [self setHeadline:@"Failed" animated:YES];
                    [self updateStatusDotForState:@"failed"];
                    self.running = NO;
                    self.finished = YES;
                    [self setRunButtonDisabledLookWithTitle:@"Failed"];
                });
                return;
            }

            int sbx_ret = sandbox_escape(self_proc);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"[*] sandbox_escape ret: %d", sbx_ret]];
            });

            // Set log callback so elevate steps appear in UI
            extern void (^sbx_ui_log)(NSString *);
            __block typeof(self) weakSelf = self;
            sbx_ui_log = ^(NSString *s) {
                dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf appendLog:s]; });
            };
            int root_ret = sandbox_elevate_to_root(self_proc);
            sbx_ui_log = NULL;
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLog:[NSString stringWithFormat:@"[*] elevate_to_root ret: %d uid=%d", root_ret, getuid()]];
                [self setProgressValue:0.7 animated:YES];
            });

            usleep(200000);

            NSString *cachedPlist = [self ads_cachedStandoff2InfoPlist];
            self.foundGamePath = cachedPlist ?: [self ads_findStandoff2InfoPlist];
            NSString *foundPath = self.foundGamePath;
            BOOL fromCache = (cachedPlist != nil);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (foundPath) {
                    [self appendLog:fromCache ? @"[*] Standoff2: cache hit" : @"[*] Standoff2: fast lookup"];
                    [self appendLog:[NSString stringWithFormat:@"[+] FOUND: %@", foundPath]];
                } else {
                    [self appendLog:@"[-] com.axlebolt.standoff2 not found"];
                }
            });
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self setProgressValue:1.0 animated:YES];
            if (success) {
                [self appendLog:@"[+] KERNEL R/W ACHIEVED"];
                [self appendLog:@"[+] SANDBOX ESCAPED"];
                [self appendLog:@"[+] ROOT ACHIEVED"];

                NSString *destPath = [self.foundGamePath stringByDeletingLastPathComponent];
                NSDictionary *bundleDestRel = @{
                    @"builtincollections_definitions": @"Data/Raw/DLC/BuiltInCollections/builtincollections_definitions.bundle",
                    @"hotwinterpartycollection_definitions": @"Data/Raw/BoltDLC/hotwinterpartycollection_definitions.bundle",
                };

                if (!destPath.length) {
                    [self appendLog:@"[-] foundGamePath пуст — некуда подменять"];
                    [self setHeadline:@"Complete" animated:YES];
                    [self updateStatusDotForState:@"done"];
                    self.running = NO;
                    self.finished = YES;
                    [self setRunButtonDisabledLookWithTitle:@"Done"];
                    return;
                }

                // Собираем задачи заранее на главном потоке
                NSMutableArray *tasks = [NSMutableArray array];
                for (NSString *bundleName in bundleDestRel) {
                    NSString *srcPath = [[NSBundle mainBundle] pathForResource:bundleName ofType:@"bundle"];
                    NSString *destRel = bundleDestRel[bundleName];
                    NSString *destPath2real = [destPath stringByAppendingPathComponent:destRel];
                    NSString *destPath2;
                    if ([destPath2real hasPrefix:@"/private/"]) {
                        destPath2 = destPath2real;
                    } else {
                        destPath2 = [destPath2real stringByReplacingOccurrencesOfString:@"/var/containers"
                                                                             withString:@"/private/var/containers"];
                    }

                    if (!srcPath.length) {
                        [self appendLog:[NSString stringWithFormat:@"[-] [%@] нет в AntiDarkSword.app/Bundle", bundleName]];
                        continue;
                    }

                    [tasks addObject:@{ @"name": bundleName, @"src": srcPath, @"dst": destPath2 }];
                }

                // vnode_redirect_file — на vnodeQueue, а не на global queue.
                // Это устраняет гонку с ads_restoreVnodes: обе стороны
                // теперь сериализованы на одной очереди, поэтому ядерные
                // kwrite64 из redirect и unredirect никогда не пересекаются.
                dispatch_async(self.vnodeQueue, ^{
                    for (NSDictionary *task in tasks) {
                        NSString *bundleName = task[@"name"];
                        NSString *srcPath    = task[@"src"];
                        NSString *destPath2  = task[@"dst"];

                        struct stat stSrc = {0}, stDst = {0};
                        int srcOk = (stat([srcPath UTF8String],   &stSrc) == 0);
                        int dstOk = (stat([destPath2 UTF8String], &stDst) == 0);

                        if (!dstOk) {
                            dispatch_async(dispatch_get_main_queue(), ^{
                                [self appendLog:[NSString stringWithFormat:@"[-] [%@] нет в игре: %@", bundleName, destPath2]];
                            });
                            continue;
                        }
                        if (!srcOk) {
                            dispatch_async(dispatch_get_main_queue(), ^{
                                [self appendLog:[NSString stringWithFormat:@"[-] [%@] src недоступен: %@", bundleName, srcPath]];
                            });
                            continue;
                        }

                        uint64_t orig_vnode = 0, orig_v_data = 0, orig_from_vnode = 0;
                        bool ok = vnode_redirect_file(
                            [destPath2 UTF8String],
                            [srcPath UTF8String],
                            &orig_vnode,
                            &orig_v_data,
                            &orig_from_vnode);

                        // Уже на vnodeQueue — addObject без вложенного dispatch_sync
                        if (ok && orig_vnode != 0) {
                            [self.redirectedVnodes addObject:@[@(orig_vnode), @(orig_v_data), @(orig_from_vnode)]];
                        }

                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self appendLog:[NSString stringWithFormat:@"[*] [%@] redirect=%d (%lld → %lld bytes)",
                                bundleName, (int)ok, (long long)stDst.st_size, (long long)stSrc.st_size]];
                            [self appendLog:ok ? [NSString stringWithFormat:@"[+] [%@] OK", bundleName]
                                            : [NSString stringWithFormat:@"[-] [%@] failed", bundleName]];
                        });
                    }

                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self setHeadline:@"Complete" animated:YES];
                        [self updateStatusDotForState:@"done"];
                        self.running = NO;
                        self.finished = YES;
                        [self setRunButtonDisabledLookWithTitle:@"Done"];
                    });
                });
            } else {
                [self appendLog:@"[-] Exploit failed"];
                [self setHeadline:@"Failed" animated:YES];
                [self updateStatusDotForState:@"failed"];
                self.running = NO;
                self.finished = YES;
                [self setRunButtonDisabledLookWithTitle:@"Failed"];
            }
        });
    });
}

// MARK: - Actions

- (void)ads_restoreVnodes {
    dispatch_sync(self.vnodeQueue, ^{
        for (NSArray *pair in self.redirectedVnodes) {
            uint64_t orig_vnode   = [pair[0] unsignedLongLongValue];
            uint64_t orig_v_data  = [pair[1] unsignedLongLongValue];
            uint64_t from_vnode   = pair.count > 2 ? [pair[2] unsignedLongLongValue] : 0;
            vnode_unredirect_file(orig_vnode, orig_v_data, from_vnode);
        }
        [self.redirectedVnodes removeAllObjects];
    });
}

- (void)dealloc {
    // Снять observer до restore: иначе нотификация может прилететь
    // в окно между концом restore и removeObserver, вызвав повторный
    // restore на частично разрушенном объекте.
    [[NSNotificationCenter defaultCenter] removeObserver:self];

    // dispatch_sync(vnodeQueue) в dealloc вызывает дедлок если dealloc
    // произошёл изнутри vnodeQueue (финальный dispatch_async на main
    // освободил последний strong ref). Watchdog убивает процесс → kernel panic.
    // Решение: restore выполняется напрямую, без dispatch_sync.
    // К этому моменту vnodeQueue уже завершил работу (finished=YES
    // гарантирует отсутствие новых задач), поэтому прямой вызов безопасен.
    for (NSArray *pair in self.redirectedVnodes) {
        uint64_t orig_vnode  = [pair[0] unsignedLongLongValue];
        uint64_t orig_v_data = [pair[1] unsignedLongLongValue];
        uint64_t from_vnode  = pair.count > 2 ? [pair[2] unsignedLongLongValue] : 0;
        vnode_unredirect_file(orig_vnode, orig_v_data, from_vnode);
    }
    [self.redirectedVnodes removeAllObjects];
}

- (void)openTelegram {
    NSURL *url = [NSURL URLWithString:@"https://t.me/"];
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

- (void)animateIn:(UIView *)view {
    view.alpha = 0;
    view.transform = CGAffineTransformMakeTranslation(0, 14);
    [UIView animateWithDuration:0.48 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0.2 options:UIViewAnimationOptionCurveEaseOut animations:^{
        view.alpha = 1;
        view.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)copyLogs {
    NSString *logs = self.logView.text;
    [UIPasteboard generalPasteboard].string = logs ? logs : @"";
    for (UIView *v in self.view.subviews) {
        if ([v isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)v;
            if ([[btn titleForState:UIControlStateNormal] isEqualToString:@"\U0001F4CB"]) {
                [btn setTitle:@"\u2705" forState:UIControlStateNormal];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [btn setTitle:@"\U0001F4CB" forState:UIControlStateNormal];
                });
                break;
            }
        }
    }
}

@end



