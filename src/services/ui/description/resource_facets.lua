-- Semantic information and control facets. Compiled descriptions confer no authority.
-- Presentation references are finite and do not carry CSS, executable Lua or JS.
return {
    schema = 'devicecode.ui.resource-facets/2',
    facets = {
        ['internet.uplink.connectivity'] = {
            resource='internet-connection', label='Uplink / connectivity',
            information={'state.availability','state.reason','connection.internet_reachable','connection.technology'},
            control={'internet.uplink.enable','internet.uplink.diagnose'},
            related={'connection-session','device'},
            glance={visual='connection-flow',headline='availability',facts={'state.availability','connection.internet_reachable'}},
            workspace={sections={'connection','evidence'}},
        },
        ['internet.uplink.routing'] = {
            resource='internet-connection', label='Uplink / routing',
            information={'routing.selected','routing.eligible','routing.carrying_traffic','routing.rank'},
            control={'internet.routing.configure'},
            related={'internet-routing-policy','local-network'},
            glance={visual='connection-flow',headline='routing',facts={'routing.selected','routing.eligible'}},
            workspace={sections={'routing','relationships','evidence'}},
        },
        ['internet.uplink.subscription'] = {
            resource='internet-connection', label='Uplink / mobile service',
            information={'subscription.name','subscription.kind','subscription.enabled','subscription.history'},
            control={'mobile-subscription.select','mobile-subscription.configure'},
            related={'mobile-subscription','device'},
            glance={visual='subscription-status',headline='subscription',facts={'subscription.name','subscription.enabled'}},
            workspace={sections={'mobile-service','evidence'}},
        },
        ['local-network.bandwidth'] = {
            resource='local-network', label='Local network / bandwidth',
            information={'effective.bandwidth','applied.bandwidth','state.reconciliation'},
            control={'intent.bandwidth','local-network.bandwidth.set'},
            related={'internet-connection'},
            glance={visual='capacity-gauge',headline='bandwidth',facts={'state.reconciliation'}},
            workspace={sections={'routing','evidence'}},
        },
    },
}
