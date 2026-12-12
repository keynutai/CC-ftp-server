import SwiftUI

struct UsersView: View {
    @EnvironmentObject private var state: AppState
    @State private var selection = Set<UserAccount.ID>()
    @State private var showingAdd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(state.users, selection: $selection) {
                TableColumn("사용자 이름", value: \.username)
                TableColumn("권한") { user in
                    Label(user.readOnly ? "읽기 전용" : "읽기/쓰기",
                          systemImage: user.readOnly ? "eye" : "pencil")
                        .foregroundStyle(user.readOnly ? .secondary : .primary)
                }
            }
            .overlay {
                if state.users.isEmpty {
                    Text("등록된 사용자가 없습니다.\n+ 버튼으로 계정을 추가하세요.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .help("사용자 추가")

                Button {
                    state.removeUsers(selection)
                    selection.removeAll()
                } label: {
                    Image(systemName: "minus")
                }
                .disabled(selection.isEmpty)
                .help("선택한 사용자 삭제")

                Button("권한 전환") { state.toggleReadOnly(selection) }
                    .disabled(selection.isEmpty)

                Spacer()

                Text("비밀번호는 해시로만 저장됩니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddUserSheet()
        }
    }
}

private struct AddUserSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var username = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var readOnly = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("사용자 추가").font(.headline)

            Form {
                TextField("사용자 이름", text: $username)
                SecureField("비밀번호", text: $password)
                SecureField("비밀번호 확인", text: $confirm)
                Toggle("읽기 전용 (업로드·삭제 불가)", isOn: $readOnly)
            }

            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("추가") { add() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func add() {
        guard password == confirm else {
            error = "비밀번호가 일치하지 않습니다."
            return
        }
        if let message = state.addUser(username: username, password: password, readOnly: readOnly) {
            error = message
        } else {
            dismiss()
        }
    }
}
