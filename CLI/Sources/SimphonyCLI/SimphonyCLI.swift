import ArgumentParser

@main
struct SimphonyCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "simphony",
        abstract: "Orchestrate your Swift Testing tests across Apple simulator runtimes.",
        version: "0.1.3",
        subcommands: [
            TestCommand.self,
            PlanCommand.self,
            DoctorCommand.self,
        ]
    )
}
