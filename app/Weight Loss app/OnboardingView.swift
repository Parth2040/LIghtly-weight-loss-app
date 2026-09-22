import SwiftUI
import PostHog

private enum GoalDateDefaults {
    static let month: Int = {
        let cal = Calendar.current
        let target = cal.date(byAdding: .month, value: 5, to: Date()) ?? Date()
        return cal.component(.month, from: target) - 1
    }()
    static let day: Int = {
        let cal = Calendar.current
        let target = cal.date(byAdding: .month, value: 5, to: Date()) ?? Date()
        return cal.component(.day, from: target) - 1
    }()
    static let year: Int = {
        let cal = Calendar.current
        let target = cal.date(byAdding: .month, value: 5, to: Date()) ?? Date()
        let targetYear = cal.component(.year, from: target)
        let currentYear = cal.component(.year, from: Date())
        return max(0, targetYear - (currentYear - 1))
    }()
}

/// Raw values are the canonical English answers: they're persisted and posted to
/// the backend (which builds the AI coach's prompt from them), so they must not
/// change with the device language. `L(rawValue)` translates them for display.
enum Gender: String, CaseIterable {
    case male = "Male"
    case female = "Female"
    case preferNotToSay = "Prefer Not To Say"
}

struct OnboardingView: View {
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var currentStep = 0
    @State private var goingForward = true   // drives the step slide direction
    @State private var name = ""
    @State private var gender: Gender? = nil
    @State private var birthMonth = 2   // March
    @State private var birthDay = 12    // 13th (0-indexed in 1...31)
    @State private var birthYear = 76   // 2000 (index in 1924...2010)
    @State private var heightCm: Double = 170.0
    @State private var weightKg: Double = 68.0  // ~150 lb
    // The unit toggles on the height and weight steps. Held here rather than
    // inside the step views so the two weight steps agree with each other and so
    // the selection can be saved as the app's display preference on completion —
    // asking someone their preferred unit and then ignoring it was the old
    // behaviour. Imperial is the default: lb, and ft + in.
    @State private var weightUnitIndex = 0      // 0=lb, 1=kg
    @State private var heightUnitIndex = 1      // 0=cm, 1=ft
    @State private var weighFrequency: String? = nil
    @State private var diet: String? = nil
    @State private var exerciseFrequency: String? = nil
    @State private var goalWeightKg: Double = 62.0
    @State private var goalMonthIndex: Int = GoalDateDefaults.month
    @State private var goalDayIndex: Int = GoalDateDefaults.day
    @State private var goalYearIndex: Int = GoalDateDefaults.year
    @State private var weightBarriers: Set<String> = []
    @State private var accomplishments: Set<String> = []
    @State private var quitBefore: String? = nil
    @State private var quitCount: String? = nil
    @State private var unhappyWithWeight: String? = nil
    @State private var unhappyDuration: String? = nil
    @State private var nothingChangesFeeling: Set<String> = []
    @State private var healthProblems: Set<String> = []
    @State private var wantsToLoseWeight: String? = nil
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    /// Result of `POST /auth/check-email` for the address entered at step 26.
    /// `nil` until asked (or when the check couldn't run), in which case the
    /// flow falls through to the create-account path exactly as it used to.
    @State private var existingAccount: EmailCheck? = nil
    /// The "I already have an account" route off the very first screen.
    @State private var showSignIn = false

    private let totalSteps = 28

    private var isDarkStep: Bool {
        currentStep == 20 || currentStep == 21 || currentStep == 22
    }

    var body: some View {
        ZStack {
            (isDarkStep ? Color.black : Color.appSurface)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                stepContent
                    .id(currentStep)
                    .transition(.push(from: goingForward ? .trailing : .leading))
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .onAppear {
            PostHogSDK.shared.capture("onboarding_started")
        }
        .fullScreenCover(isPresented: $showSignIn) {
            SignInView(
                onSignedIn: {
                    showSignIn = false
                    finishAsReturningUser()
                },
                onCancel: { showSignIn = false }
            )
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: goBack) {
                ZStack {
                    if isDarkStep {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 36, height: 36)
                    }
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        // On a fact step this sits on the white circle above, so
                        // it stays literally black; everywhere else it's ink on
                        // the page and has to follow the appearance.
                        .foregroundColor(isDarkStep ? .black : .appInk)
                }
            }
            .opacity(currentStep == 0 || currentStep == 25 ? 0 : 1)
            .disabled(currentStep == 0 || currentStep == 25)
            .accessibilityLabel("Back")

            OnboardingProgressBar(current: currentStep + 1, total: totalSteps, isDark: isDarkStep)
                .accessibilityLabel("Progress")
                .accessibilityValue(LFormat("Step %1$lld of %2$lld", currentStep + 1, totalSteps))

            // First screen only, and deliberately quiet: signing up is the main
            // path and shouldn't compete with this. But a returning user had no
            // way in at all — they had to answer all 28 steps before the app
            // even asked for their email.
            if currentStep == 0 {
                Button { showSignIn = true } label: {
                    Text("Sign in")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    /// A returning user is fully signed in and their account has already been
    /// pulled down by `SyncManager.signIn`. Everything they answered on the way
    /// here is deliberately dropped — the server copy is the real one.
    private func finishAsReturningUser() {
        PostHogSDK.shared.capture("onboarding_resolved_to_sign_in",
                                  properties: ["step": currentStep])
        hasCompletedOnboarding = true
    }

    @ViewBuilder
    private var stepContent: some View {
        switch currentStep {
        case 0:
            NameStepView(name: $name, onNext: goForward)
        case 1:
            GenderStepView(selectedGender: $gender, onNext: goForward)
        case 2:
            BirthdayStepView(
                selectedMonth: $birthMonth,
                selectedDay: $birthDay,
                selectedYear: $birthYear,
                onNext: goForward
            )
        case 3:
            HeightStepView(heightCm: $heightCm, unitIndex: $heightUnitIndex, onNext: goForward)
        case 4:
            WeightStepView(weightKg: $weightKg, unitIndex: $weightUnitIndex, onNext: goForward)
        case 5:
            RadioListStepView(
                title: "How often do you weigh yourself?",
                options: ["Everyday", "Once A Week", "Once A Month", "Never"],
                selection: $weighFrequency,
                onNext: goForward
            )
        case 6:
            RadioListStepView(
                title: "Do you follow a diet?",
                options: ["No Restrictions", "Vegetarian", "Vegan", "Pescatarian",
                          "Keto", "Low-Carb", "Mediterranean", "Gluten-Free",
                          "Dairy-Free", "Plant-Based", "Other"],
                selection: $diet,
                onNext: goForward,
                centerTitle: true
            )
        case 7:
            RadioListStepView(
                title: "How often do you exercise each week?",
                options: ["1–2 times", "3–4 times", "5–6 times", "Inconsistent", "Never"],
                selection: $exerciseFrequency,
                onNext: goForward,
                centerTitle: true
            )
        case 8:
            WeightStepView(
                weightKg: $goalWeightKg,
                title: "What is your goal weight?",
                unitIndex: $weightUnitIndex,
                onNext: goForward
            )
        case 9:
            GoalDateStepView(
                selectedMonth: $goalMonthIndex,
                selectedDay: $goalDayIndex,
                selectedYear: $goalYearIndex,
                onNext: goForward
            )
        case 10:
            GoalMotivationStepView(
                weightKg: weightKg,
                goalWeightKg: goalWeightKg,
                goalMonthIndex: goalMonthIndex,
                goalDayIndex: goalDayIndex,
                goalYearIndex: goalYearIndex,
                onNext: goForward
            )
        case 12:
            MultiSelectStepView(
                title: "What is stopping you from losing weight?",
                options: ["Lack of motivation", "Busy schedule", "Unhealthy habits",
                          "Lack of accountability", "Unrealistic expectations",
                          "Emotional eating", "Not knowing what to eat"],
                selections: $weightBarriers,
                onNext: goForward
            )
        case 13:
            MultiSelectStepView(
                title: "What would you like to accomplish?",
                options: ["Lose weight", "Get healthier", "Build strength",
                          "Feel more confident", "Have more energy",
                          "Create healthy habits", "Improve fitness"],
                selections: $accomplishments,
                onNext: goForward
            )
        case 14:
            SingleCheckboxStepView(
                title: "Have you quit your weight loss journey before?",
                options: ["Yes", "No"],
                selection: $quitBefore,
                onNext: goForward
            )
        case 15:
            SingleCheckboxStepView(
                title: "How many times have you quit?",
                options: ["Once", "Twice", "Too many to count"],
                selection: $quitCount,
                onNext: goForward
            )
        case 16:
            SingleCheckboxStepView(
                title: "Are you unhappy with your weight?",
                options: ["Yes", "No"],
                selection: $unhappyWithWeight,
                onNext: goForward
            )
        case 17:
            SingleCheckboxStepView(
                title: "How long have you been unhappy with your weight?",
                options: ["Less than 6 months", "6 months – 1 year", "1 – 3 years", "3 – 5 years", "More than 5 years"],
                selection: $unhappyDuration,
                onNext: goForward
            )
        case 18:
            MultiSelectStepView(
                title: "If nothing changes in the next 5 years, how will you feel?",
                options: ["Disappointed", "Worried about health", "Unmotivated", "Indifferent", "Other"],
                selections: $nothingChangesFeeling,
                onNext: goForward
            )
        case 19:
            MultiSelectStepView(
                title: "Has your weight caused any health problems?",
                options: ["High blood pressure", "Type 2 diabetes / prediabetes", "Joint or knee pain",
                          "Back pain", "Sleep apnea or poor sleep", "Low energy / fatigue",
                          "High cholesterol", "None of the above"],
                selections: $healthProblems,
                onNext: goForward
            )
        case 20:
            DarkFactStepView(
                title: "**1 in 5 Strokes** Tied to\nBeing Overweight",
                bodyText: "Being categorised as overweight increases your risk of stroke by 22% and if you are obese that risk increases by 64%.",
                source: "Source: World Stroke Organization — \"Weight and Stroke Risk\" (WSO Don't Be The One Public Information Leaflet, 2021)",
                onNext: goForward
            )
        case 21:
            DarkFactStepView(
                title: "Being Overweight Is Linked\nto **13 Types of Cancer**",
                bodyText: "The risk of cancer increases with the more excess weight a person gains and the longer a person is overweight.",
                source: "Source: CDC — \"Obesity and Cancer,\" National Center for Chronic Disease Prevention and Health Promotion; Division of Cancer Prevention and Control (June 11, 2025)",
                onNext: goForward
            )
        case 22:
            DarkFactStepView(
                title: "Excess Weight Linked to\n**1 in 6 U.S. Deaths**",
                bodyText: "Excess weight or obesity boosts risk of death by anywhere from 22% to 91%—significantly more than previously believed.",
                source: "Source: CU Boulder Today — \"Excess weight, obesity more deadly than previously believed,\" Lisa Marshall (Feb. 23, 2023)",
                onNext: goForward
            )
        case 23:
            WantToLoseWeightStepView(selection: $wantsToLoseWeight, onNext: goForward)
        case 24:
            SignatureStepView(name: name, onNext: goForward)
        case 25:
            PreparingStepView(onFinish: goForward)
        case 26:
            EmailStepView(email: $email, existingAccount: $existingAccount, onNext: goForward)
        case 27:
            // Branch on who this is. A returning user gets one password field and
            // keeps their account; a new one gets password-plus-confirm. Before
            // this, everyone got the create path and a returning user's signup
            // failed silently with a 409.
            if let existing = existingAccount, existing.exists {
                SignInView(
                    prefilledEmail: email,
                    emailIsLocked: true,
                    isDeletedAccount: existing.deleted,
                    onSignedIn: finishAsReturningUser,
                    onCancel: {
                        // Back to the email step, forgetting the lookup so a new
                        // address is checked fresh.
                        existingAccount = nil
                        goBack()
                    }
                )
            } else {
                CreatePasswordStepView(email: email, password: $password,
                                       confirmPassword: $confirmPassword, onNext: goForward)
            }
        case 11:
            JourneyCalendarStepView(
                weightKg: weightKg,
                goalWeightKg: goalWeightKg,
                goalMonthIndex: goalMonthIndex,
                goalDayIndex: goalDayIndex,
                goalYearIndex: goalYearIndex,
                onNext: goForward
            )
        default:
            Spacer()
        }
    }

    private func goForward() {
        if currentStep < totalSteps - 1 {
            let next: Int
            if currentStep == 14 && quitBefore != "Yes" {
                next = 16
            } else if currentStep == 16 && unhappyWithWeight != "Yes" {
                next = 18
            } else {
                next = currentStep + 1
            }
            PostHogSDK.shared.capture("onboarding_step_completed",
                                      properties: ["step": currentStep, "next_step": next])
            goingForward = true
            withAnimation(.easeInOut(duration: 0.3)) { currentStep = next }
        } else {
            let ud = UserDefaults.standard
            ud.set(name, forKey: "userName")
            ud.set(email, forKey: "userEmail")   // drives the review-account subscription override
            ud.set(weightKg, forKey: "startWeightKg")
            ud.set(weightKg, forKey: "currentWeightKg")
            ud.set(weightKg, forKey: "previousWeightKg")
            ud.set(goalWeightKg, forKey: "goalWeightKg")
            // Carry the unit the user actually entered their numbers in through
            // to the rest of the app, so a kg user never has to find the Settings
            // toggle. Values stay stored in kg/cm regardless — this is display
            // only. See `WeightFormat` / `HeightFormat`.
            ud.set(weightUnitIndex == 1 ? "kg" : "lbs", forKey: "weightUnit")
            ud.set(heightUnitIndex == 0 ? "cm" : "ft",  forKey: "heightUnit")
            ud.set(Array(nothingChangesFeeling).joined(separator: ","), forKey: "nothingChangesFeelings")
            ud.set(Array(accomplishments).joined(separator: ","), forKey: "accomplishments")
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            let todayStr = df.string(from: Date())
            ud.set(todayStr, forKey: "weightLogDatesCSV")
            ud.set("\(todayStr):\(weightKg)", forKey: "weightHistoryCSV")

            // Record onboarding completion. The user is *not* identified here —
            // `SyncManager.completeOnboarding` does that once signup returns the
            // backend account id, which is the distinct id. This event fires
            // against the anonymous id and `identify` merges it in afterwards.
            PostHogSDK.shared.capture("onboarding_completed", properties: [
                "start_weight_kg": weightKg,
                "goal_weight_kg":  goalWeightKg,
                "total_steps":     totalSteps
            ])

            // Create the account on the backend and save the onboarding profile
            // (used later to build the AI coach's system prompt).
            SyncManager.shared.completeOnboarding(
                email: email,
                password: password,
                onboarding: buildOnboardingPayload()
            )

            hasCompletedOnboarding = true
        }
    }

    /// Maps the onboarding answers to the backend's expected fields (see
    /// ONBOARDING_FIELDS in server.py). Weights are in kg; dates are ISO strings.
    private func buildOnboardingPayload() -> [String: Any] {
        var payload: [String: Any] = [
            "name":            name,
            "height_cm":       heightCm,
            "start_weight_kg": weightKg,
            "goal_weight_kg":  goalWeightKg,
        ]
        if let gender { payload["gender"] = gender.rawValue }

        // Birthday: birthYear is an index into 1924...2010; day/month are 0-based.
        let birthYearValue = 1924 + birthYear
        payload["birth_date"] = String(format: "%04d-%02d-%02d", birthYearValue, birthMonth + 1, birthDay + 1)

        // Goal date: goalYearIndex is an index where 0 == (currentYear - 1).
        let currentYear = Calendar.current.component(.year, from: Date())
        let goalYearValue = (currentYear - 1) + goalYearIndex
        payload["goal_date"] = String(format: "%04d-%02d-%02d", goalYearValue, goalMonthIndex + 1, goalDayIndex + 1)

        if let weighFrequency    { payload["weigh_frequency"]     = weighFrequency }
        if let diet              { payload["diet"]                = diet }
        if let exerciseFrequency { payload["exercise_frequency"]  = exerciseFrequency }
        if !weightBarriers.isEmpty        { payload["weight_barriers"]         = Array(weightBarriers) }
        if !accomplishments.isEmpty       { payload["accomplishments"]         = Array(accomplishments) }
        if let quitBefore        { payload["quit_before"]         = quitBefore }
        if let quitCount         { payload["quit_count"]          = quitCount }
        if let unhappyWithWeight { payload["unhappy_with_weight"] = unhappyWithWeight }
        if let unhappyDuration   { payload["unhappy_duration"]    = unhappyDuration }
        if !nothingChangesFeeling.isEmpty { payload["nothing_changes_feeling"] = Array(nothingChangesFeeling) }
        if !healthProblems.isEmpty        { payload["health_problems"]         = Array(healthProblems) }
        if let wantsToLoseWeight { payload["wants_to_lose_weight"] = wantsToLoseWeight }
        return payload
    }

    private func goBack() {
        guard currentStep > 0 else { return }
        let prev: Int
        if currentStep == 16 && quitBefore != "Yes" {
            prev = 14
        } else if currentStep == 18 && unhappyWithWeight != "Yes" {
            prev = 16
        } else {
            prev = currentStep - 1
        }
        goingForward = false
        withAnimation(.easeInOut(duration: 0.3)) { currentStep = prev }
    }
}

// MARK: - Progress Bar

struct OnboardingProgressBar: View {
    let current: Int
    let total: Int
    var isDark: Bool = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(isDark ? Color.white.opacity(0.3) : Color(.systemGray5))
                    .frame(height: 4)
                Capsule()
                    .fill(isDark ? Color.white : Color.appInk)
                    .frame(width: geo.size.width * CGFloat(current) / CGFloat(total), height: 4)
                    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: current)
            }
        }
        .frame(height: 4)
    }
}

// MARK: - Step 1: Name

struct NameStepView: View {
    @Binding var name: String
    let onNext: () -> Void
    @FocusState private var isFocused: Bool

    private var isNextEnabled: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What should I call you?")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            nameField
                .padding(.top, 32)
                .padding(.horizontal, 24)

            Spacer()
            bottomSection
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { isFocused = true }
    }

    private var nameField: some View {
        HStack(spacing: 12) {
            Image(systemName: "person")
                .foregroundColor(.secondary)
                .font(.system(size: 16))

            TextField("Your name", text: $name)
                .font(.system(size: 16))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                .focused($isFocused)
                .submitLabel(.next)
                .onSubmit { if isNextEnabled { onNext() } }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isFocused ? Color.appInk : Color(.systemGray4), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.15), value: isFocused)
    }

    private var bottomSection: some View {
        VStack(spacing: 12) {
            Button(action: onNext) {
                Text("Next")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(isNextEnabled ? Color.appInk : Color.appInk.opacity(0.25))
                    )
            }
            .disabled(!isNextEnabled)
            .animation(.easeInOut(duration: 0.15), value: isNextEnabled)

            Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 36)
    }
}

// MARK: - Step 2: Gender

struct GenderStepView: View {
    @Binding var selectedGender: Gender?
    let onNext: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What is your gender?")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            VStack(spacing: 12) {
                ForEach(Gender.allCases, id: \.self) { gender in
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            selectedGender = gender
                        }
                    } label: {
                        HStack(spacing: 16) {
                            radioCircle(isSelected: selectedGender == gender)

                            Text(L(gender.rawValue))
                                .font(.system(size: 17, weight: .medium))
                                .foregroundColor(selectedGender == gender ? .white : .primary)

                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 18)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(selectedGender == gender ? Color.appInk : Color(.systemGray6))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 32)

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(selectedGender != nil ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                }
                .disabled(selectedGender == nil)
                .animation(.easeInOut(duration: 0.15), value: selectedGender)

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func radioCircle(isSelected: Bool) -> some View {
        ZStack {
            if isSelected {
                Circle()
                    .strokeBorder(Color.appOnInk, lineWidth: 2)
                    .frame(width: 28, height: 28)
                Circle()
                    .fill(Color.appOnInk)
                    .frame(width: 10, height: 10)
            } else {
                Circle()
                    .fill(Color(.systemGray3))
                    .frame(width: 28, height: 28)
            }
        }
    }
}

// MARK: - Step 3: Birthday

struct BirthdayStepView: View {
    @Binding var selectedMonth: Int
    @Binding var selectedDay: Int
    @Binding var selectedYear: Int
    let onNext: () -> Void

    private let months = LocalizedCalendar.shortMonthSymbols
    private let days = Array(1...31).map { String($0) }
    private let years = Array(1924...2010).map { String($0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("When were you born?")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            Spacer()

            ZStack {
                DateWheelPicker(
                    month: $selectedMonth,
                    day: $selectedDay,
                    year: $selectedYear,
                    months: months,
                    days: days,
                    years: years
                )
                .frame(height: 250)

                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.appInk, lineWidth: 2)
                    .frame(height: 50)
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
            }

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(Color.appInk)
                        )
                }

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - UIKit wheel picker (no native selection lines)

private class NoIndicatorPickerView: UIPickerView {
    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews where subview.frame.height < 2 {
            subview.backgroundColor = .clear
        }
    }
}

struct DateWheelPicker: UIViewRepresentable {
    @Binding var month: Int
    @Binding var day: Int
    @Binding var year: Int
    let months: [String]
    let days: [String]
    let years: [String]

    func makeUIView(context: Context) -> UIPickerView {
        let picker = NoIndicatorPickerView()
        picker.dataSource = context.coordinator
        picker.delegate = context.coordinator
        picker.selectRow(month, inComponent: 0, animated: false)
        picker.selectRow(day, inComponent: 1, animated: false)
        picker.selectRow(year, inComponent: 2, animated: false)
        return picker
    }

    func updateUIView(_ uiView: UIPickerView, context: Context) {
        if uiView.selectedRow(inComponent: 0) != month {
            uiView.selectRow(month, inComponent: 0, animated: false)
        }
        if uiView.selectedRow(inComponent: 1) != day {
            uiView.selectRow(day, inComponent: 1, animated: false)
        }
        if uiView.selectedRow(inComponent: 2) != year {
            uiView.selectRow(year, inComponent: 2, animated: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, UIPickerViewDataSource, UIPickerViewDelegate {
        var parent: DateWheelPicker

        init(_ parent: DateWheelPicker) { self.parent = parent }

        func numberOfComponents(in pickerView: UIPickerView) -> Int { 3 }

        func pickerView(_ pickerView: UIPickerView, numberOfRowsInComponent component: Int) -> Int {
            switch component {
            case 0: return parent.months.count
            case 1: return parent.days.count
            case 2: return parent.years.count
            default: return 0
            }
        }

        func pickerView(_ pickerView: UIPickerView, viewForRow row: Int, forComponent component: Int, reusing view: UIView?) -> UIView {
            let label = (view as? UILabel) ?? UILabel()
            label.textAlignment = .center
            label.font = UIFont.systemFont(ofSize: 18)
            let isSelected = pickerView.selectedRow(inComponent: component) == row
            label.textColor = isSelected ? .label : UIColor.systemGray
            switch component {
            case 0: label.text = parent.months[row]
            case 1: label.text = parent.days[row]
            case 2: label.text = parent.years[row]
            default: break
            }
            return label
        }

        func pickerView(_ pickerView: UIPickerView, rowHeightForComponent component: Int) -> CGFloat { 50 }

        func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
            switch component {
            case 0: parent.month = row
            case 1: parent.day = row
            case 2: parent.year = row
            default: break
            }
            pickerView.reloadComponent(component)
        }
    }
}

// MARK: - Reusable Radio List Step

/// `title` and `options` arrive as English source text — the selection is stored
/// and uploaded verbatim — so both are run through `L(_:)` only when drawn.
struct RadioListStepView: View {
    let title: String
    let options: [String]
    @Binding var selection: String?
    let onNext: () -> Void
    var centerTitle: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L(title))
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(centerTitle ? .center : .leading)
                .frame(maxWidth: .infinity, alignment: centerTitle ? .center : .leading)
                .padding(.top, 44)
                .padding(.horizontal, 24)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { selection = option }
                        } label: {
                            HStack(spacing: 16) {
                                ZStack {
                                    if selection == option {
                                        Circle()
                                            .strokeBorder(Color.appOnInk, lineWidth: 2)
                                            .frame(width: 28, height: 28)
                                        Circle()
                                            .fill(Color.appOnInk)
                                            .frame(width: 10, height: 10)
                                    } else {
                                        Circle()
                                            .fill(Color(.systemGray3))
                                            .frame(width: 28, height: 28)
                                    }
                                }
                                Text(L(option))
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundColor(selection == option ? .white : .primary)
                                Spacer()
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 18)
                            .background(
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(selection == option ? Color.appInk : Color(.systemGray6))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 32)
                .padding(.bottom, 16)
            }

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(selection != nil ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                }
                .disabled(selection == nil)
                .animation(.easeInOut(duration: 0.15), value: selection)

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Unit Toggle

struct UnitToggle: View {
    let options: [String]
    @Binding var selectedIndex: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { selectedIndex = i }
                } label: {
                    // Unit symbols (lb/kg, cm/ft) read the same in every
                    // supported language, so they're drawn as-is.
                    Text(verbatim: options[i])
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(selectedIndex == i ? .primary : .secondary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(selectedIndex == i ? Color.appSurface : Color.clear)
                                .shadow(color: selectedIndex == i ? .black.opacity(0.12) : .clear,
                                        radius: 4, y: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.systemGray6)))
    }
}

// MARK: - Step 4: Height

struct HeightStepView: View {
    @Binding var heightCm: Double
    /// Parent-owned, so the choice survives the step and becomes the app's
    /// `heightUnit` preference. See the note on `WeightStepView.unitIndex`.
    @Binding var unitIndex: Int       // 0=cm, 1=ft
    @State private var dragStartCm: Double? = nil
    let onNext: () -> Void

    private var isImperial: Bool { unitIndex == 1 }
    private let pixelsPerInch: CGFloat = 28
    private let pixelsPerCm: CGFloat = 11

    private var displayText: String {
        if isImperial {
            let totalInches = Int((heightCm / 2.54).rounded())
            return "\(totalInches / 12)'\(totalInches % 12)\""
        } else {
            return decimalString(heightCm, fractionDigits: 0)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("How tall are you?")
                .font(.system(size: 28, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 44)
                .padding(.horizontal, 24)

            UnitToggle(options: ["cm", "ft"], selectedIndex: $unitIndex)
                .padding(.top, 20)

            GeometryReader { geo in
                ZStack {
                    Canvas { context, size in
                        let centerY = size.height / 2
                        if isImperial {
                            for inch in 48...95 {
                                let dy = CGFloat(Double(inch) - heightCm / 2.54) * pixelsPerInch
                                let y = centerY - dy
                                guard y > -50 && y < size.height + 50 else { continue }
                                let isFoot = inch % 12 == 0
                                let tickW: CGFloat = isFoot ? 80 : 40
                                context.stroke(Path { p in
                                    p.move(to: .init(x: 0, y: y))
                                    p.addLine(to: .init(x: tickW, y: y))
                                }, with: .color(.gray.opacity(0.55)), lineWidth: isFoot ? 1.5 : 1)
                                if isFoot {
                                    context.draw(
                                        Text(verbatim: "\(inch / 12)'")
                                            .font(.system(size: 13))
                                            .foregroundColor(.secondary),
                                        at: .init(x: tickW + 8, y: y), anchor: .leading
                                    )
                                }
                            }
                        } else {
                            for cm in 100...250 {
                                let dy = CGFloat(Double(cm) - heightCm) * pixelsPerCm
                                let y = centerY - dy
                                guard y > -50 && y < size.height + 50 else { continue }
                                let isMajor = cm % 10 == 0
                                let tickW: CGFloat = isMajor ? 80 : (cm % 5 == 0 ? 55 : 35)
                                context.stroke(Path { p in
                                    p.move(to: .init(x: 0, y: y))
                                    p.addLine(to: .init(x: tickW, y: y))
                                }, with: .color(.gray.opacity(0.55)), lineWidth: isMajor ? 1.5 : 1)
                                if isMajor {
                                    context.draw(
                                        Text(verbatim: "\(cm)")
                                            .font(.system(size: 13))
                                            .foregroundColor(.secondary),
                                        at: .init(x: tickW + 8, y: y), anchor: .leading
                                    )
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .gesture(
                        DragGesture()
                            .onChanged { val in
                                if dragStartCm == nil { dragStartCm = heightCm }
                                let start = dragStartCm!
                                if isImperial {
                                    let delta = Double(-val.translation.height / pixelsPerInch)
                                    let newIn = max(48, min(95, start / 2.54 + delta))
                                    heightCm = newIn * 2.54
                                } else {
                                    let delta = Double(-val.translation.height / pixelsPerCm)
                                    heightCm = max(100, min(250, start + delta))
                                }
                            }
                            .onEnded { _ in
                                dragStartCm = nil
                                if isImperial {
                                    heightCm = (heightCm / 2.54).rounded() * 2.54
                                } else {
                                    heightCm = heightCm.rounded()
                                }
                            }
                    )
                    // Make the drag-ruler operable with VoiceOver (swipe up/down).
                    .accessibilityElement()
                    .accessibilityLabel("Height")
                    .accessibilityValue(LFormat(isImperial ? "%@ feet and inches" : "%@ centimeters", displayText))
                    .accessibilityAdjustableAction { direction in
                        if isImperial {
                            let inches = (heightCm / 2.54).rounded() + (direction == .increment ? 1 : -1)
                            heightCm = max(48, min(95, inches)) * 2.54
                        } else {
                            heightCm = max(100, min(250, heightCm.rounded() + (direction == .increment ? 1 : -1)))
                        }
                    }

                    Rectangle()
                        .frame(maxWidth: .infinity)
                        .frame(height: 2)
                        .foregroundColor(.appInk)
                        .allowsHitTesting(false)

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: displayText)
                            .font(.system(size: 52, weight: .bold))
                        Text(L(isImperial ? "ft" : "cm"))
                            .font(.system(size: 20))
                            .foregroundColor(.secondary)
                    }
                    .padding(.leading, geo.size.width * 0.35)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.top, 20)

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
                }
                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Step 5: Weight

struct WeightStepView: View {
    @Binding var weightKg: Double
    var title: String = "What is your current weight?"
    /// Owned by `OnboardingView` so the current-weight and goal-weight steps
    /// agree, and so the choice can be persisted as the user's display
    /// preference on completion. It used to be local `@State`: the goal step
    /// reset to pounds after you'd picked kg, and the preference was discarded
    /// entirely once onboarding finished.
    @Binding var unitIndex: Int       // 0=lb, 1=kg
    @State private var dragStartKg: Double? = nil
    let onNext: () -> Void

    private var isImperial: Bool { unitIndex == 0 }
    private let pixelsPerLb: CGFloat = 36
    private let pixelsPerKg: CGFloat = 80

    private var weightLb: Double { weightKg * WeightFormat.kgToLbs }

    private var displayText: String {
        decimalString(isImperial ? weightLb : weightKg)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(L(title))
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 44)
                .padding(.horizontal, 24)

            UnitToggle(options: ["lb", "kg"], selectedIndex: $unitIndex)
                .padding(.top, 24)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: displayText)
                    .font(.system(size: 64, weight: .bold))
                Text(L(isImperial ? "lb" : "kg"))
                    .font(.system(size: 20))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 28)

            Spacer()

            ZStack(alignment: .top) {
                Canvas { context, size in
                    let centerX = size.width / 2

                    if isImperial {
                        let ppu = pixelsPerLb
                        let halfVisible = Double(size.width / ppu / 2) + 2
                        let minHalf = max(0, Int((weightLb - halfVisible) * 2))
                        let maxHalf = Int((weightLb + halfVisible) * 2)
                        guard minHalf <= maxHalf else { return }
                        for lbHalf in minHalf...maxHalf {
                            let lb = Double(lbHalf) / 2.0
                            let x = centerX + CGFloat(lb - weightLb) * ppu
                            guard x >= -10 && x <= size.width + 10 else { continue }
                            let isWhole = lbHalf % 2 == 0
                            let tickH: CGFloat = isWhole ? 30 : 16
                            context.stroke(Path { p in
                                p.move(to: .init(x: x, y: 0))
                                p.addLine(to: .init(x: x, y: tickH))
                            }, with: .color(.gray.opacity(0.55)), lineWidth: 1)
                            if isWhole {
                                context.draw(
                                    Text(verbatim: "\(lbHalf / 2)")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary),
                                    at: .init(x: x, y: tickH + 5), anchor: .top
                                )
                            }
                        }
                    } else {
                        let ppu = pixelsPerKg
                        let halfVisible = Double(size.width / ppu / 2) + 1
                        let minTenth = max(0, Int((weightKg - halfVisible) * 10))
                        let maxTenth = Int((weightKg + halfVisible) * 10)
                        guard minTenth <= maxTenth else { return }
                        for kgTenth in minTenth...maxTenth {
                            let kg = Double(kgTenth) / 10.0
                            let x = centerX + CGFloat(kg - weightKg) * ppu
                            guard x >= -10 && x <= size.width + 10 else { continue }
                            let isWhole = kgTenth % 10 == 0
                            let tickH: CGFloat = isWhole ? 30 : 14
                            context.stroke(Path { p in
                                p.move(to: .init(x: x, y: 0))
                                p.addLine(to: .init(x: x, y: tickH))
                            }, with: .color(.gray.opacity(0.55)), lineWidth: 1)
                            if isWhole {
                                context.draw(
                                    Text(verbatim: "\(kgTenth / 10)")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary),
                                    at: .init(x: x, y: tickH + 5), anchor: .top
                                )
                            }
                        }
                    }

                    // Center selection indicator
                    context.stroke(Path { p in
                        p.move(to: .init(x: centerX, y: 0))
                        p.addLine(to: .init(x: centerX, y: 50))
                    }, with: .color(.appInk), lineWidth: 2)
                }
                .frame(height: 80)
                .gesture(
                    DragGesture()
                        .onChanged { val in
                            if dragStartKg == nil { dragStartKg = weightKg }
                            let start = dragStartKg!
                            if isImperial {
                                let delta = Double(-val.translation.width / pixelsPerLb)
                                let newLb = max(66, min(700, start * WeightFormat.kgToLbs + delta))
                                weightKg = newLb / WeightFormat.kgToLbs
                            } else {
                                let delta = Double(-val.translation.width / pixelsPerKg)
                                weightKg = max(30, min(300, start + delta))
                            }
                        }
                        .onEnded { _ in
                            dragStartKg = nil
                            if isImperial {
                                let rounded = (weightLb * 2).rounded() / 2
                                weightKg = rounded / WeightFormat.kgToLbs
                            } else {
                                weightKg = (weightKg * 2).rounded() / 2
                            }
                        }
                )
                // Make the drag-ruler operable with VoiceOver (swipe up/down).
                .accessibilityElement()
                .accessibilityLabel(L(title))
                .accessibilityValue(LFormat(isImperial ? "%@ pounds" : "%@ kilograms", displayText))
                .accessibilityAdjustableAction { direction in
                    if isImperial {
                        let lb = (weightLb * 2).rounded() / 2 + (direction == .increment ? 0.5 : -0.5)
                        weightKg = max(66, min(700, lb)) / WeightFormat.kgToLbs
                    } else {
                        let kg = (weightKg * 2).rounded() / 2 + (direction == .increment ? 0.5 : -0.5)
                        weightKg = max(30, min(300, kg))
                    }
                }
            }

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
                }
                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Step 9: Goal Date

struct GoalDateStepView: View {
    @Binding var selectedMonth: Int
    @Binding var selectedDay: Int
    @Binding var selectedYear: Int
    let onNext: () -> Void

    private let months = LocalizedCalendar.shortMonthSymbols
    private let days = Array(1...31).map { String($0) }
    private var years: [String] {
        let currentYear = Calendar.current.component(.year, from: Date())
        return Array((currentYear - 1)...(currentYear + 10)).map { String($0) }
    }

    private var durationText: String {
        let currentYear = Calendar.current.component(.year, from: Date())
        let actualYear = (currentYear - 1) + selectedYear
        var comps = DateComponents()
        comps.year = actualYear
        comps.month = selectedMonth + 1
        comps.day = selectedDay + 1
        let cal = Calendar.current
        guard let goalDate = cal.date(from: comps), goalDate > Date() else {
            return L("Select a future date")
        }
        let diff = cal.dateComponents([.month, .day], from: Date(), to: goalDate)
        return LocalizedDuration.monthsAndDays(months: diff.month ?? 0, days: diff.day ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("When do you want to reach your goal?")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            Text(durationText)
                .font(.system(size: 17, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemGray6)))
                .padding(.horizontal, 24)
                .padding(.top, 24)

            Spacer()

            ZStack {
                DateWheelPicker(
                    month: $selectedMonth,
                    day: $selectedDay,
                    year: $selectedYear,
                    months: months,
                    days: days,
                    years: years
                )
                .frame(height: 250)

                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.appInk, lineWidth: 2)
                    .frame(height: 50)
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
            }

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
                }
                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Step 10: Goal Motivation

struct GoalMotivationStepView: View {
    let weightKg: Double
    let goalWeightKg: Double
    let goalMonthIndex: Int
    let goalDayIndex: Int
    let goalYearIndex: Int
    let onNext: () -> Void

    private var weightDiffLbs: Double {
        abs(weightKg - goalWeightKg) * WeightFormat.kgToLbs
    }

    private var monthsToGoal: Int {
        let currentYear = Calendar.current.component(.year, from: Date())
        let actualYear = (currentYear - 1) + goalYearIndex
        var comps = DateComponents()
        comps.year = actualYear
        comps.month = goalMonthIndex + 1
        comps.day = goalDayIndex + 1
        let cal = Calendar.current
        guard let goalDate = cal.date(from: comps) else { return 5 }
        let diff = cal.dateComponents([.month], from: Date(), to: goalDate)
        return max(1, diff.month ?? 5)
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 20) {
                Text(LFormat("Your goal to lose %1$@ lbs in %2$@ is not hard.",
                             decimalString(weightDiffLbs, fractionDigits: 2),
                             LFormat("%lld months", monthsToGoal)))
                    .font(.system(size: 32, weight: .bold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Text("90% of users say that they reach their goal using Lightly.")
                    .font(.system(size: 16))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
                }
                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Multi-Select Step (checkboxes)

/// Like `RadioListStepView`, `title`/`options` are English source text that only
/// gets translated at draw time — the selections themselves stay English.
struct MultiSelectStepView: View {
    let title: String
    let options: [String]
    @Binding var selections: Set<String>
    let onNext: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L(title))
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    ForEach(options, id: \.self) { option in
                        let isSelected = selections.contains(option)
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                if isSelected { selections.remove(option) }
                                else { selections.insert(option) }
                            }
                        } label: {
                            HStack(spacing: 16) {
                                checkBox(isSelected: isSelected)
                                Text(L(option))
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundColor(isSelected ? .white : .primary)
                                Spacer()
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 18)
                            .background(
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(isSelected ? Color.appInk : Color(.systemGray6))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 32)
                .padding(.bottom, 16)
            }

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(!selections.isEmpty ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                }
                .disabled(selections.isEmpty)
                .animation(.easeInOut(duration: 0.15), value: selections.isEmpty)

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func checkBox(isSelected: Bool) -> some View {
        ZStack {
            if isSelected {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.appOnInk)
                    .frame(width: 26, height: 26)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.appInk)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(.systemGray3), lineWidth: 1.5)
                    .frame(width: 26, height: 26)
            }
        }
    }
}

// MARK: - Single-Select Checkbox Step

/// English source text in, translated only at draw time — see
/// `RadioListStepView`.
struct SingleCheckboxStepView: View {
    let title: String
    let options: [String]
    @Binding var selection: String?
    let onNext: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L(title))
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            VStack(spacing: 12) {
                ForEach(options, id: \.self) { option in
                    let isSelected = selection == option
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            selection = option
                        }
                    } label: {
                        HStack(spacing: 16) {
                            checkBox(isSelected: isSelected)
                            Text(L(option))
                                .font(.system(size: 17, weight: .medium))
                                .foregroundColor(isSelected ? .white : .primary)
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 18)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(isSelected ? Color.appInk : Color(.systemGray6))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 32)

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(selection != nil ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                }
                .disabled(selection == nil)
                .animation(.easeInOut(duration: 0.15), value: selection)

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func checkBox(isSelected: Bool) -> some View {
        ZStack {
            if isSelected {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.appOnInk)
                    .frame(width: 26, height: 26)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.appInk)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(.systemGray3), lineWidth: 1.5)
                    .frame(width: 26, height: 26)
            }
        }
    }
}

// MARK: - Step 11: Journey Calendar

enum CalendarDayState {
    case past, today, inRange, outOfRange
}

struct CalendarDayCell: View {
    let day: Int
    let state: CalendarDayState

    var body: some View {
        VStack(spacing: 3) {
            Text(verbatim: "\(day)")
                .font(.system(size: 16))
                .foregroundColor(.primary)

            switch state {
            case .today:
                Circle()
                    .strokeBorder(Color.appInk, lineWidth: 2)
                    .frame(width: 32, height: 32)
            case .inRange:
                Circle()
                    .fill(Color(.systemGreen))
                    .frame(width: 32, height: 32)
                    .overlay(
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                    )
            case .past, .outOfRange:
                Color.clear.frame(width: 32, height: 32)
            }
        }
        .frame(height: 60)
    }
}

struct MonthCalendarView: View {
    let year: Int
    let month: Int
    let today: Date
    let goalDate: Date
    let lbsThisMonth: Double

    private let cal = Calendar.current
    private let weekdayHeaders = LocalizedCalendar.veryShortWeekdaySymbols

    private var monthTitle: String {
        var c = DateComponents(); c.year = year; c.month = month; c.day = 1
        return LocalizedCalendar.monthAndYear(cal.date(from: c) ?? Date())
    }

    private var daysInMonth: Int {
        var c = DateComponents(); c.year = year; c.month = month; c.day = 1
        guard let d = cal.date(from: c) else { return 30 }
        return cal.range(of: .day, in: .month, for: d)?.count ?? 30
    }

    private var firstWeekdayOffset: Int {
        var c = DateComponents(); c.year = year; c.month = month; c.day = 1
        guard let d = cal.date(from: c) else { return 0 }
        return cal.component(.weekday, from: d) - 1
    }

    private func dayState(_ day: Int) -> CalendarDayState {
        var c = DateComponents(); c.year = year; c.month = month; c.day = day
        guard let date = cal.date(from: c) else { return .outOfRange }
        let d = cal.startOfDay(for: date)
        let t = cal.startOfDay(for: today)
        let g = cal.startOfDay(for: goalDate)
        if d < t { return .past }
        if d == t { return .today }
        if d <= g { return .inRange }
        return .outOfRange
    }

    var body: some View {
        VStack(spacing: 8) {
            Text(monthTitle)
                .font(.system(size: 22, weight: .bold))
                .padding(.top, 28)

            if lbsThisMonth > 0.05 {
                HStack(spacing: 4) {
                    Text(verbatim: "↘")
                    Text(LFormat("%.1f lbs planned this month", lbsThisMonth))
                }
                .font(.system(size: 14))
                .foregroundColor(Color(.systemGreen))
            }

            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(weekdayHeaders[i])
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 6)

            let rows = (firstWeekdayOffset + daysInMonth + 6) / 7
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { col in
                        let dayNum = row * 7 + col - firstWeekdayOffset + 1
                        Group {
                            if dayNum >= 1 && dayNum <= daysInMonth {
                                CalendarDayCell(day: dayNum, state: dayState(dayNum))
                            } else {
                                Color.clear.frame(height: 60)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
}

struct JourneyCalendarStepView: View {
    let weightKg: Double
    let goalWeightKg: Double
    let goalMonthIndex: Int
    let goalDayIndex: Int
    let goalYearIndex: Int
    let onNext: () -> Void

    private let cal = Calendar.current
    private var today: Date { cal.startOfDay(for: Date()) }

    private var goalDate: Date {
        let currentYear = cal.component(.year, from: Date())
        let actualYear = (currentYear - 1) + goalYearIndex
        var c = DateComponents()
        c.year = actualYear; c.month = goalMonthIndex + 1; c.day = goalDayIndex + 1
        return cal.date(from: c) ?? Date()
    }

    private var totalDays: Int {
        max(1, cal.dateComponents([.day], from: today, to: goalDate).day ?? 1)
    }

    private var weightDiffLbs: Double {
        max(0, (weightKg - goalWeightKg) * WeightFormat.kgToLbs)
    }

    private var goalWeightLbs: Double { goalWeightKg * WeightFormat.kgToLbs }

    private var timelineDays: Int {
        max(0, cal.dateComponents([.day], from: today, to: goalDate).day ?? 0)
    }

    private var months: [(year: Int, month: Int)] {
        var result: [(Int, Int)] = []
        var cursor = today
        let goalComps = cal.dateComponents([.year, .month], from: goalDate)
        while result.count <= 24 {
            let c = cal.dateComponents([.year, .month], from: cursor)
            let y = c.year ?? 2026, m = c.month ?? 1
            result.append((y, m))
            if y == goalComps.year && m == goalComps.month { break }
            cursor = cal.date(byAdding: .month, value: 1, to: cursor) ?? cursor
        }
        return result
    }

    private func lbsForMonth(year: Int, month: Int) -> Double {
        var c = DateComponents(); c.year = year; c.month = month; c.day = 1
        guard let first = cal.date(from: c) else { return 0 }
        let dim = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        c.day = dim
        guard let last = cal.date(from: c) else { return 0 }
        let rangeStart = max(first, today)
        let rangeEnd = min(last, goalDate)
        guard rangeEnd >= rangeStart else { return 0 }
        let days = (cal.dateComponents([.day], from: rangeStart, to: rangeEnd).day ?? 0) + 1
        return Double(days) / Double(totalDays) * weightDiffLbs
    }

    var body: some View {
        VStack(spacing: 0) {
            // Summary card
            VStack(spacing: 14) {
                Text("Your Weight Loss Journey")
                    .font(.system(size: 17, weight: .bold))

                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        Text(LFormat("%.1f lbs", goalWeightLbs))
                            .font(.system(size: 22, weight: .bold))
                        Text("Goal Weight")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)

                    Rectangle()
                        .fill(Color(.systemGray4))
                        .frame(width: 1, height: 44)

                    VStack(spacing: 4) {
                        Text(LFormat("%lld days", timelineDays))
                            .font(.system(size: 22, weight: .bold))
                        Text("Timeline")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }

                Text("This is what your journey could look like!")
                    .font(.system(size: 14, weight: .medium))
                    .italic()
                    .foregroundColor(Color(.systemGreen))
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(.systemGray6)))
            .padding(.horizontal, 16)
            .padding(.top, 8)

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(0..<months.count, id: \.self) { i in
                        MonthCalendarView(
                            year: months[i].year,
                            month: months[i].month,
                            today: today,
                            goalDate: goalDate,
                            lbsThisMonth: lbsForMonth(year: months[i].year, month: months[i].month)
                        )
                    }
                }
                .padding(.bottom, 16)
            }

            Button(action: onNext) {
                HStack(spacing: 8) {
                    Text("Next")
                    Image(systemName: "arrow.right")
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.appOnInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Step 23: Want to Lose Weight

struct WantToLoseWeightStepView: View {
    @Binding var selection: String?
    let onNext: () -> Void

    private let risks = [
        "1 in 5 Strokes Tied to Being Overweight",
        "Being Overweight Is Linked to 13 Types of Cancer",
        "Excess Weight Linked to 1 in 6 U.S. Deaths"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Do you want to lose weight?")
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            VStack(spacing: 12) {
                ForEach(["Yes", "No"], id: \.self) { option in
                    let isSelected = selection == option
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { selection = option }
                    } label: {
                        HStack(spacing: 16) {
                            checkBox(isSelected: isSelected)
                            Text(L(option))
                                .font(.system(size: 17, weight: .medium))
                                .foregroundColor(isSelected ? .white : .primary)
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 18)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(isSelected ? Color.appInk : Color(.systemGray6))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 32)

            if selection == "No" {
                VStack(spacing: 14) {
                    ForEach(risks, id: \.self) { risk in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 16))
                                .foregroundColor(.primary)
                                .padding(.top, 1)
                            Text(L(risk))
                                .font(.system(size: 15))
                                .foregroundColor(.primary)
                            Spacer()
                        }
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemGray6)))
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(selection == "Yes" ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                }
                .disabled(selection != "Yes")
                .animation(.easeInOut(duration: 0.15), value: selection)

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func checkBox(isSelected: Bool) -> some View {
        ZStack {
            if isSelected {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.appOnInk)
                    .frame(width: 26, height: 26)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.appInk)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(.systemGray3), lineWidth: 1.5)
                    .frame(width: 26, height: 26)
            }
        }
    }
}

// MARK: - Dark Fact Step

struct DarkFactStepView: View {
    /// Headline with the accented span wrapped in `**…**`, so each translation
    /// can put the emphasis where its own word order needs it (the old
    /// highlighted-part / regular-part split fixed it in place). `\n` still
    /// forces the designed line break.
    let title: String
    let bodyText: String
    let source: String
    let onNext: () -> Void

    private let accentColor = Color(red: 0.84, green: 0.27, blue: 0.22)

    private var titleAttributedString: AttributedString {
        var result = AttributedString()
        for (index, segment) in L(title).components(separatedBy: "**").enumerated()
        where !segment.isEmpty {
            var piece = AttributedString(segment)
            piece.swiftUI.foregroundColor = index.isMultiple(of: 2) ? .white : accentColor
            result += piece
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 24) {
                Text(titleAttributedString)
                    .font(.system(size: 34, weight: .bold))
                    .multilineTextAlignment(.center)

                Text(L(bodyText))
                    .font(.system(size: 16))
                    .foregroundColor(Color(.systemGray))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Next")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white))
                }

                Text(L(source))
                    .font(.system(size: 12))
                    .foregroundColor(Color(.systemGray))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Step 24: Signature

struct SignatureCanvasView: View {
    @Binding var lines: [[CGPoint]]
    @State private var currentLine: [CGPoint] = []

    var body: some View {
        Canvas { context, _ in
            for line in lines + [currentLine] {
                guard line.count > 1 else { continue }
                var path = Path()
                path.move(to: line[0])
                for point in line.dropFirst() {
                    path.addLine(to: point)
                }
                context.stroke(
                    path,
                    with: .color(.appInk),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { val in currentLine.append(val.location) }
                .onEnded { _ in
                    lines.append(currentLine)
                    currentLine = []
                }
        )
    }
}

struct SignatureStepView: View {
    let name: String
    let onNext: () -> Void
    @State private var lines: [[CGPoint]] = []

    private var hasSignature: Bool { !lines.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(LFormat("Sign your commitment, %@.", name))
                .font(.system(size: 28, weight: .bold))
                .padding(.top, 44)
                .padding(.horizontal, 24)

            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(.systemGray6))

                SignatureCanvasView(lines: $lines)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .frame(height: 280)
            .padding(.horizontal, 24)
            .padding(.top, 32)

            HStack {
                Spacer()
                Button {
                    lines = []
                } label: {
                    Text("Clear")
                        .font(.system(size: 15))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color(.systemGray6)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Start your Journey")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(hasSignature ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                }
                .disabled(!hasSignature)
                .animation(.easeInOut(duration: 0.15), value: hasSignature)

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Step 25: Preparing

struct PreparingStepView: View {
    let onFinish: () -> Void
    @State private var progress: Double = 0
    @State private var completedCount: Int = 0

    private let tasks: [(emoji: String, label: String)] = [
        ("🎯", "Setting realistic expectations"),
        ("📊", "Building weight predictions"),
        ("📈", "Tracking your weight trends"),
        ("🏁", "Processing your weight goal")
    ]

    var body: some View {
        VStack(spacing: 0) {
            Text("Preparing your weight loss plan")
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .padding(.top, 44)
                .padding(.horizontal, 24)

            ZStack {
                Circle()
                    .stroke(Color(.systemGray5), lineWidth: 14)

                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.appInk, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.06), value: progress)

                Text(percentString(progress))
                    .font(.system(size: 48, weight: .bold))
                    .contentTransition(.numericText())
                    .animation(.linear(duration: 0.06), value: Int(progress * 100))
            }
            .frame(width: 180, height: 180)
            .padding(.top, 40)

            VStack(spacing: 12) {
                ForEach(tasks.indices, id: \.self) { i in
                    preparingRow(emoji: tasks[i].emoji, label: tasks[i].label, done: i < completedCount)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 32)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await runAnimation() }
    }

    @ViewBuilder
    private func preparingRow(emoji: String, label: String, done: Bool) -> some View {
        HStack(spacing: 16) {
            Text(verbatim: emoji)
                .font(.system(size: 24))
                .grayscale(done ? 0 : 1)
                .opacity(done ? 1 : 0.5)
            Text(L(label))
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(done ? .primary : .secondary)
            Spacer()
            if done {
                Circle()
                    .fill(Color(.systemGreen))
                    .frame(width: 28, height: 28)
                    .overlay(
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                    )
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(done ? Color(red: 0.9, green: 1.0, blue: 0.91) : Color(.systemGray6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(done ? Color(.systemGreen).opacity(0.4) : Color.clear, lineWidth: 1.5)
        )
        .animation(.easeInOut(duration: 0.35), value: done)
    }

    @MainActor
    private func runAnimation() async {
        let tick: Double = 0.05
        let stages: [(end: Double, progress: Double)] = [
            (3.0,  0.28),
            (6.0,  0.55),
            (9.0,  0.78),
            (12.0, 1.0)
        ]
        var elapsed: Double = 0

        while elapsed < 12.0 {
            elapsed = min(elapsed + tick, 12.0)

            let p: Double
            if elapsed <= stages[0].end {
                p = elapsed / stages[0].end * stages[0].progress
            } else if elapsed <= stages[1].end {
                let t = (elapsed - stages[0].end) / (stages[1].end - stages[0].end)
                p = stages[0].progress + t * (stages[1].progress - stages[0].progress)
            } else if elapsed <= stages[2].end {
                let t = (elapsed - stages[1].end) / (stages[2].end - stages[1].end)
                p = stages[1].progress + t * (stages[2].progress - stages[1].progress)
            } else {
                let t = (elapsed - stages[2].end) / (stages[3].end - stages[2].end)
                p = stages[2].progress + t * (stages[3].progress - stages[2].progress)
            }

            progress = p
            if elapsed >= stages[0].end && completedCount < 1 { withAnimation { completedCount = 1 } }
            if elapsed >= stages[1].end && completedCount < 2 { withAnimation { completedCount = 2 } }
            if elapsed >= stages[2].end && completedCount < 3 { withAnimation { completedCount = 3 } }
            if elapsed >= stages[3].end && completedCount < 4 { withAnimation { completedCount = 4 } }

            try? await Task.sleep(for: .seconds(tick))
        }

        try? await Task.sleep(for: .seconds(0.8))
        onFinish()
    }
}

// MARK: - Step 26: Email

struct EmailStepView: View {
    @Binding var email: String
    /// Filled in before advancing, so the next step knows whether to ask for a
    /// new password or an existing one.
    @Binding var existingAccount: EmailCheck?
    let onNext: () -> Void

    @FocusState private var isFocused: Bool
    @State private var isChecking = false

    private var isNextEnabled: Bool {
        let t = email.trimmingCharacters(in: .whitespaces)
        return t.contains("@") && t.contains(".") && !t.isEmpty && !isChecking
    }

    /// Ask the server whether this address is already taken, then advance.
    ///
    /// Failure is deliberately non-blocking: if the lookup can't run — offline,
    /// or an older deployment without the route — we leave `existingAccount` nil
    /// and fall through to the create-account path, which behaves exactly as it
    /// did before and still resolves a collision via the 409-then-login retry in
    /// `SyncManager`. Nobody gets stuck at the door because a lookup failed.
    private func checkThenAdvance() {
        guard isNextEnabled else { return }
        isChecking = true
        let address = email.trimmingCharacters(in: .whitespaces).lowercased()

        Task {
            let result = try? await LightAPI.shared.checkEmail(address)
            await MainActor.run {
                existingAccount = result
                isChecking = false
                if result?.exists == true { Haptics.impact(.light) }
                onNext()
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What's your email?")
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 44)
                .padding(.horizontal, 24)

            HStack(spacing: 12) {
                Image(systemName: "envelope")
                    .foregroundColor(.secondary)
                    .font(.system(size: 16))

                TextField("Enter your email address", text: $email)
                    .font(.system(size: 16))
                    .keyboardType(.emailAddress)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($isFocused)
                    .submitLabel(.next)
                    .onSubmit(checkThenAdvance)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isFocused ? Color.appInk : Color(.systemGray4), lineWidth: 1)
            )
            .animation(.easeInOut(duration: 0.15), value: isFocused)
            .padding(.horizontal, 24)
            .padding(.top, 32)

            Spacer()

            VStack(spacing: 12) {
                Button(action: checkThenAdvance) {
                    ZStack {
                        if isChecking {
                            ProgressView().tint(.appOnInk)
                        } else {
                            Text("Next")
                                .font(.system(size: 17, weight: .semibold))
                        }
                    }
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .fill(isNextEnabled ? Color.appInk : Color.appInk.opacity(0.25))
                    )
                }
                .disabled(!isNextEnabled)
                .animation(.easeInOut(duration: 0.15), value: isNextEnabled)

                Text("We use this information to give daily personalized tips\nto reach your weight loss goals.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { isFocused = true }
    }
}

// MARK: - Step 27: Create Password

struct CreatePasswordStepView: View {
    let email: String
    @Binding var password: String
    @Binding var confirmPassword: String
    let onNext: () -> Void

    @State private var showPassword = false
    @State private var showConfirm = false
    @FocusState private var focusedField: PasswordField?

    enum PasswordField: Hashable { case password, confirm }

    private var isLongEnough: Bool { password.count >= 6 }
    private var passwordsMatch: Bool { !password.isEmpty && password == confirmPassword }
    private var isNextEnabled: Bool { isLongEnough && passwordsMatch }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 8) {
                Text("Create a password")
                    .font(.system(size: 28, weight: .bold))

                Text(LFormat("Creating account for: %@", email))
                    .font(.system(size: 15))
                    .foregroundColor(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 44)
            .padding(.horizontal, 24)

            VStack(spacing: 12) {
                passwordField(placeholder: "Password", text: $password,
                              show: $showPassword, field: .password) {
                    focusedField = .confirm
                }
                passwordField(placeholder: "Confirm password", text: $confirmPassword,
                              show: $showConfirm, field: .confirm) {
                    if isNextEnabled { onNext() }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 32)

            VStack(alignment: .leading, spacing: 10) {
                validationRow("At least 6 characters", met: isLongEnough)
                validationRow("Passwords match", met: passwordsMatch)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)

            ReferralCodeSection()
                .padding(.horizontal, 24)
                .padding(.top, 24)

            Spacer()

            VStack(spacing: 12) {
                Button(action: onNext) {
                    Text("Create Account")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(isNextEnabled ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                }
                .disabled(!isNextEnabled)
                .animation(.easeInOut(duration: 0.15), value: isNextEnabled)

                Text("Your password must be at least 6 characters long and secure.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func passwordField(placeholder: String, text: Binding<String>,
                               show: Binding<Bool>, field: PasswordField,
                               onSubmit: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "lock")
                .foregroundColor(.secondary)
                .font(.system(size: 16))

            if show.wrappedValue {
                TextField(L(placeholder), text: text)
                    .font(.system(size: 16))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: field)
                    .submitLabel(field == .password ? .next : .done)
                    .onSubmit(onSubmit)
            } else {
                SecureField(L(placeholder), text: text)
                    .font(.system(size: 16))
                    .focused($focusedField, equals: field)
                    .submitLabel(field == .password ? .next : .done)
                    .onSubmit(onSubmit)
            }

            Button { show.wrappedValue.toggle() } label: {
                Image(systemName: show.wrappedValue ? "eye.slash" : "eye")
                    .foregroundColor(.secondary)
                    .font(.system(size: 16))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .stroke(focusedField == field ? Color.appInk : Color(.systemGray4), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.15), value: focusedField)
    }

    @ViewBuilder
    private func validationRow(_ label: String, met: Bool) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(met ? Color.appInk : Color(.systemGray4))
                    .frame(width: 22, height: 22)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.appOnInk)
            }
            Text(L(label))
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(met ? .primary : .secondary)
        }
        .animation(.easeInOut(duration: 0.2), value: met)
    }
}

// MARK: - Referral code (on the account-creation step)

/// The optional "Have a referral code?" affordance.
///
/// It lives on the account-creation screen rather than being its own step, for
/// the reason every extra onboarding step is expensive: this flow is already 28
/// screens, and the overwhelming majority of users have no code. So it collapses
/// to a single quiet line and only becomes a field when tapped.
///
/// The subtle part is *when* the code can actually be applied. There is no
/// account yet on this screen — signup happens when "Create Account" is pressed,
/// and can be deferred for hours if the device is offline. So this validates the
/// code against an unauthenticated lookup (instant feedback, establishes nothing)
/// and hands it to `ReferralStore`; `SyncManager` binds it the moment a token
/// exists. The server is still the only thing that decides whether the referral
/// is real.
struct ReferralCodeSection: View {
    @State private var isExpanded = false
    @State private var code = ""
    @State private var isChecking = false
    @State private var applied = false
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    private var normalized: String { ReferralStore.normalize(code) }
    private var canApply: Bool { normalized.count >= 4 && !isChecking }

    var body: some View {
        Group {
            if applied {
                appliedState
            } else if isExpanded {
                entryState
            } else {
                collapsedState
            }
        }
        .animation(Motion.spring, value: isExpanded)
        .animation(Motion.spring, value: applied)
        .onAppear {
            // Survives going back a step and returning.
            if let existing = ReferralStore.pendingCode, !existing.isEmpty {
                code = existing
                applied = true
            }
        }
    }

    // MARK: States

    private var collapsedState: some View {
        Button {
            Haptics.impact(.light)
            isExpanded = true
            focused = true
        } label: {
            HStack(spacing: 6) {
                Text("Have a referral code?")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                Text("Enter code")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.appInk)
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.appInk)
                Spacer()
            }
        }
        .transition(.opacity)
    }

    private var entryState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Referral code")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)

            HStack(spacing: 10) {
                // A sample code, not prose — the catalogue entry keeps it
                // identical in every language so nobody "translates" it.
                TextField("ABC123", text: $code)
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { if canApply { apply() } }
                    .onChange(of: code) { _, _ in errorMessage = nil }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.chip)
                            .stroke(errorMessage != nil ? Color.red
                                    : (focused ? Color.appInk : Color(.systemGray4)),
                                    lineWidth: 1)
                    )

                Button(action: apply) {
                    Group {
                        if isChecking {
                            ProgressView().tint(.appOnInk)
                        } else {
                            Text("Apply").font(.system(size: 15, weight: .semibold))
                        }
                    }
                    .foregroundColor(.appOnInk)
                    .frame(width: 78)
                    .padding(.vertical, 13)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.chip)
                            .fill(canApply ? Color.appInk : Color.appInk.opacity(0.25))
                    )
                }
                .disabled(!canApply)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundColor(.red)
                    .transition(.opacity)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// Confirmation, worded carefully. The days are *not* earned yet — they're
    /// granted after the subscription completes — so this promises a future
    /// reward, never a delivered one.
    private var appliedState: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 17))
                .foregroundColor(.appAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Referral applied 🎉")
                    .font(.system(size: 15, weight: .semibold))
                // Their benefit is the discounted offering they'll be shown at the
                // paywall — not bonus days. Promising days here would be a lie:
                // under the current policy only the referrer receives them.
                Text("You'll get a special discounted price when you subscribe.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .fill(Color.appAccentSoft)
        )
        .transition(.opacity)
    }

    // MARK: Apply

    private func apply() {
        let candidate = normalized
        guard !candidate.isEmpty else { return }
        focused = false
        isChecking = true
        errorMessage = nil

        Task {
            defer { isChecking = false }
            do {
                guard try await LightAPI.shared.validateReferral(code: candidate) else {
                    withAnimation(Motion.snap) {
                        errorMessage = String(localized: "Invalid referral code.")
                    }
                    Haptics.warning()
                    return
                }
                ReferralStore.pendingCode = candidate
                code = candidate
                Haptics.success()
                withAnimation(Motion.spring) { applied = true }
            } catch {
                // Offline or a stale deploy: accept the code rather than blocking
                // signup on a lookup. It's queued either way, and `/referrals/apply`
                // is the real gate — a bad code is simply rejected there and
                // silently dropped, which costs the user nothing.
                ReferralStore.pendingCode = candidate
                code = candidate
                withAnimation(Motion.spring) { applied = true }
            }
        }
    }
}


#Preview {
    OnboardingView()
}
